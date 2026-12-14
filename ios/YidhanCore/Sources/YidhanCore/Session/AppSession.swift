import Foundation
import Observation

/// The app's sign-in and vault state, for milestone 166: sign in, unlock, lock, sign out,
/// auto-lock. It never writes to the server. It talks to an `AuthGateway`, which has no
/// write method, and unlocks through `PassphraseUnlock.unlock(passphrase:reader:)`,
/// whose reader cannot write. `followUp` (migration, key-check upgrade, recovery offer)
/// is wiped and dropped: those writes belong to milestone 169.
///
/// Every change of user or vault state bumps `epoch`. A sign-in or unlock that was
/// started under an older epoch drops its result when it finishes, so an unlock still
/// running when the reader signs out hands its keys to nobody.
@MainActor
@Observable
public final class AppSession {
    public enum Screen: Equatable, Sendable {
        /// No project URL or key in the build. No network call is made.
        case notConfigured
        /// Restoring a stored session at launch.
        case starting
        case signIn
        /// The account has no `encryption_salt`. Setup happens on the web.
        case needsWebSetup
        case locked
        case unlocked
    }

    /// What the unlock form shows under the field.
    public enum UnlockNotice: Equatable, Sendable {
        case message(String)
        /// Five wrong passphrases in a row. The text counts down; see `unlockNoticeText`.
        case lockedOut
    }

    /// The web's default: new accounts start on the "My device" preset, which locks
    /// after 1 hour idle (`src/lib/securityPresets.ts`). On iPhone the clock runs while
    /// the app is in the background.
    public static let defaultAutoLockAfter: Duration = .seconds(60 * 60)

    public private(set) var screen: Screen
    public private(set) var user: SignedInUser?
    public private(set) var signInError: String?
    public private(set) var unlockNotice: UnlockNotice?
    /// A sign-in or an unlock is running.
    public private(set) var isWorking = false

    /// The open vault's keys. Tests assert on this, not on the screen.
    public let keyHolder = VaultKeyHolder()
    /// The decrypted notes, for `.unlocked` only. Cleared on every way out of it.
    public let library = Library()
    public let autoLockAfter: Duration
    /// The auto-lock setting for an account (`AppSettings.autoLock(for:)`), nil for Off.
    /// Read each time the app goes to the background, so a change applies from the next
    /// time and never locks now. Unset, `autoLockAfter` applies.
    @ObservationIgnored public var autoLockSetting: (@MainActor (LowercaseUUID?) -> Duration?)?

    @ObservationIgnored private let gateway: (any AuthGateway)?
    @ObservationIgnored private let puller: (any NotePuller)?
    @ObservationIgnored private let unlocker: Unlocker
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var backgroundedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lockAfterThisBackground: Duration?
    @ObservationIgnored private var lockouts: [LowercaseUUID: Lockout] = [:]
    @ObservationIgnored private var hasStarted = false
    /// The server sign-out still running. A sign-in waits for it, so a late global
    /// logout cannot end the session that sign-in creates.
    @ObservationIgnored private var pendingSignOut: Task<Void, Never>?

    private struct Lockout {
        var failedAttempts = 0
        var lockedUntil: ContinuousClock.Instant?
    }

    /// The unlock procedure. Tests wrap the real one to see the keys it returns.
    typealias Unlocker = @Sendable (String, any AccountMetadataReader) async throws -> PassphraseUnlock.Outcome

    /// - Parameters:
    ///   - gateway: nil when the build has no configuration. The session then stays on
    ///     `.notConfigured` and does nothing.
    ///   - now: a monotonic clock that keeps counting while the device sleeps.
    public convenience init(
        gateway: (any AuthGateway)?,
        autoLockAfter: Duration = AppSession.defaultAutoLockAfter,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.init(gateway: gateway, autoLockAfter: autoLockAfter, now: now) { passphrase, reader in
            try await PassphraseUnlock.unlock(passphrase: passphrase, reader: reader)
        }
    }

    init(
        gateway: (any AuthGateway)?,
        autoLockAfter: Duration = AppSession.defaultAutoLockAfter,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
        unlocker: @escaping Unlocker
    ) {
        self.gateway = gateway
        puller = gateway?.notePuller
        self.autoLockAfter = autoLockAfter
        self.now = now
        self.unlocker = unlocker
        screen = gateway == nil ? .notConfigured : .starting
    }

    // MARK: Launch

    /// Restores a stored session. Runs once, at launch.
    public func start() async {
        guard let gateway, screen == .starting, !hasStarted else { return }
        hasStarted = true
        epoch += 1
        let started = epoch
        do {
            let restored = try await gateway.restoreSession()
            guard epoch == started else { return }
            if let restored {
                await enterLocked(restored)
            } else {
                screen = .signIn
            }
        } catch {
            guard epoch == started else { return }
            // A rejected session is already cleared by the gateway. Any other failure
            // also lands on sign-in; a new sign-in replaces whatever is stored.
            showSignIn()
        }
    }

    // MARK: Sign-in and sign-out

    public func signIn(email: String, password: String) async {
        guard let gateway, screen == .signIn, !isWorking else { return }
        signInError = nil
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !password.isEmpty else { return }

        epoch += 1
        let started = epoch
        isWorking = true
        if let pendingSignOut {
            await pendingSignOut.value
            guard epoch == started else { return }
        }
        do {
            let signedIn = try await gateway.signIn(email: email, password: password)
            guard epoch == started else { return }
            isWorking = false
            await enterLocked(signedIn)
        } catch {
            guard epoch == started else { return }
            isWorking = false
            signInError = SignInErrorText.text(for: error)
        }
    }

    /// Clears the keys and the screen first, then ends the session on the server. A
    /// sign-in started meanwhile waits until the server sign-out has finished.
    public func signOut() async {
        guard let gateway, screen != .notConfigured else { return }
        showSignIn()
        let previous = pendingSignOut
        let task = Task {
            await previous?.value
            await gateway.signOut()
        }
        pendingSignOut = task
        await task.value
        if pendingSignOut == task { pendingSignOut = nil }
    }

    // MARK: Unlock and lock

    /// Unlocks with a passphrase. The caller has already taken the text out of the field
    /// and cleared it.
    public func unlock(passphrase: String) async {
        guard let gateway, screen == .locked, let user, !isWorking else { return }
        unlockNotice = nil
        guard !passphrase.isEmpty else {
            unlockNotice = .message(UnlockCopy.emptyPassphrase)
            return
        }
        guard lockoutSecondsRemaining == nil else {
            unlockNotice = .lockedOut
            return
        }

        // A new epoch, so the setup check still reading from the screen's arrival cannot
        // move the screen or sign out from under this unlock.
        epoch += 1
        let started = epoch
        isWorking = true
        let reader = ExpectedUserReader(base: gateway.metadataReader, userId: user.id)
        // Argon2id runs once or twice inside; keep it off the main actor.
        let unlocker = self.unlocker
        let result: Result<PassphraseUnlock.Outcome, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try await unlocker(passphrase, reader))
            } catch {
                return .failure(error)
            }
        }.value

        // The follow-up tickets hold their own key copies and are never run here.
        if case .success(.unlocked(let unlocked)) = result {
            unlocked.followUp.wipe()
        }

        // Locked, signed out or switched user while it ran: the result goes nowhere, and
        // its keys are wiped first. Each of those reset `isWorking` itself.
        guard epoch == started else { return Self.discard(result) }
        isWorking = false
        guard screen == .locked, self.user == user else { return Self.discard(result) }

        switch result {
        case .success(.unlocked(let unlocked)):
            lockouts[user.id] = nil
            keyHolder.hold(unlocked.keys, for: user.id)
            screen = .unlocked
        case .success(.wrongPassphrase):
            recordFailedAttempt(for: user.id)
        case .failure(let error):
            handleUnlockFailure(error)
        }
    }

    private static func discard(_ result: Result<PassphraseUnlock.Outcome, any Error>) {
        if case .success(.unlocked(let unlocked)) = result {
            unlocked.keys.wipe()
        }
    }

    /// "Lock now". Keeps the user signed in.
    public func lock() {
        guard screen == .unlocked || screen == .locked else { return }
        epoch += 1
        keyHolder.clear()
        library.clear()
        isWorking = false
        unlockNotice = nil
        screen = .locked
    }

    // MARK: Library

    /// Pulls and decrypts the library for the open vault. Pull to refresh calls it again.
    ///
    /// Read-only: the puller has no write path. The result is dropped when the epoch,
    /// the screen or the user changed while it ran, so a pull that returns after a lock,
    /// a sign-out or a sign-in as someone else shows and keeps nothing.
    public func loadLibrary() async {
        guard screen == .unlocked, let puller, let keys = keyHolder.keys, let userId = keyHolder.userId else { return }
        let started = epoch
        let generation = library.beginLoad()
        // Decrypting and previewing every note is CPU work; keep it off the main actor.
        let result: Result<[LibraryNote], any Error> = await Task.detached(priority: .userInitiated) {
            do {
                let rows = try await puller.pull(for: userId)
                return .success(try LibraryBuilder.build(rows, keys: keys, userId: userId))
            } catch {
                return .failure(error)
            }
        }.value
        guard epoch == started, screen == .unlocked, keyHolder.userId == userId else { return }

        switch result {
        case .success(let notes):
            library.finishLoad(generation, with: .success(notes))
        case .failure(AuthGatewayError.sessionRejected):
            showSignIn()
        case .failure(AuthGatewayError.network):
            library.finishLoad(generation, with: .failure(.offline))
        case .failure(is LibraryBuilder.Failure):
            library.finishLoad(generation, with: .failure(.unsafeData))
        case .failure:
            library.finishLoad(generation, with: .failure(.server))
        }
    }

    /// The scene changed phase. Only the background counts toward auto-lock; inactive
    /// changes nothing here. The privacy cover is the view's (`PrivacyCover`).
    public func sceneDidChange(to phase: AppPhase) {
        switch phase {
        case .background: didEnterBackground()
        case .active: didBecomeActive()
        case .inactive: break
        }
    }

    // MARK: Auto-lock

    /// The app went to the background.
    public func didEnterBackground() {
        guard backgroundedAt == nil else { return }
        backgroundedAt = now()
        if let autoLockSetting {
            lockAfterThisBackground = autoLockSetting(user?.id)
        } else {
            lockAfterThisBackground = autoLockAfter
        }
    }

    /// The app is in front again. Locks when it was away for the auto-lock time or longer.
    public func didBecomeActive() {
        guard let since = backgroundedAt else { return }
        backgroundedAt = nil
        guard let limit = lockAfterThisBackground, since.duration(to: now()) >= limit else { return }
        if screen == .unlocked || (screen == .locked && isWorking) {
            lock()
        }
    }

    // MARK: Lockout

    /// Seconds left in the current user's lockout, or nil when the form is open.
    public var lockoutSecondsRemaining: Int? {
        guard let user, let until = lockouts[user.id]?.lockedUntil else { return nil }
        let left = now().duration(to: until)
        guard left > .zero else { return nil }
        let (seconds, attoseconds) = left.components
        return max(1, Int(seconds) + (attoseconds > 0 ? 1 : 0))
    }

    /// The notice as text, with the lockout counted down. Nil when there is nothing to
    /// show, a lockout that has run out included.
    public var unlockNoticeText: String? {
        switch unlockNotice {
        case .none: nil
        case .message(let text): text
        case .lockedOut: lockoutSecondsRemaining.map(UnlockCopy.lockedOut(seconds:))
        }
    }

    // MARK: Private

    private func enterLocked(_ signedIn: SignedInUser) async {
        keyHolder.clear()
        library.clear()
        user = signedIn
        unlockNotice = nil
        signInError = nil
        screen = .locked
        await checkSetUp(for: signedIn)
    }

    /// One fresh read on reaching the unlock screen: an account with no passphrase sees
    /// "Finish setup on the web" before it types anything, and a session the server
    /// refuses goes back to sign-in.
    private func checkSetUp(for signedIn: SignedInUser) async {
        guard let gateway else { return }
        let started = epoch
        do {
            let account = try await gateway.metadataReader.readAccount()
            guard epoch == started, screen == .locked, user == signedIn, account.userId == signedIn.id else { return }
            if !(account.metadata["encryption_salt"]?.isTruthy ?? false) {
                screen = .needsWebSetup
            }
        } catch AuthGatewayError.sessionRejected {
            guard epoch == started else { return }
            showSignIn()
        } catch {
            // Offline or a server error: stay on the unlock screen. Unlocking reads again
            // and says what went wrong.
        }
    }

    private func handleUnlockFailure(_ error: any Error) {
        switch error {
        case PassphraseUnlock.Failure.notSetUp:
            screen = .needsWebSetup
        case PassphraseUnlock.Failure.invalidSalt:
            unlockNotice = .message(UnlockCopy.invalidSalt)
        case PassphraseUnlock.Failure.incompleteKeyCheck:
            unlockNotice = .message(UnlockCopy.incompleteKeyCheck)
        case PassphraseUnlock.Failure.unsupportedKeyCheckFormat:
            unlockNotice = .message(UnlockCopy.unsupportedKeyCheckFormat)
        case AuthGatewayError.sessionRejected:
            showSignIn()
        case AuthGatewayError.network:
            unlockNotice = .message(UnlockCopy.network)
        case is KeyMemoryError:
            // A key was wiped under the procedure: nothing opened, so ask again.
            unlockNotice = .message(UnlockCopy.generic)
        default:
            unlockNotice = .message(UnlockCopy.generic)
        }
    }

    private func recordFailedAttempt(for userId: LowercaseUUID) {
        var lockout = lockouts[userId] ?? Lockout()
        lockout.failedAttempts += 1
        if lockout.failedAttempts >= UnlockCopy.maxFailedAttempts {
            lockout.lockedUntil = now().advanced(by: .seconds(UnlockCopy.lockoutSeconds))
            lockout.failedAttempts = 0
            lockouts[userId] = lockout
            unlockNotice = .lockedOut
        } else {
            lockout.lockedUntil = nil
            lockouts[userId] = lockout
            unlockNotice = .message(UnlockCopy.wrongPassphrase(attemptsRemaining: UnlockCopy.maxFailedAttempts - lockout.failedAttempts))
        }
    }

    /// Back to sign-in with nothing of the last user left on screen or in memory.
    private func showSignIn() {
        epoch += 1
        keyHolder.clear()
        library.clear()
        user = nil
        signInError = nil
        unlockNotice = nil
        isWorking = false
        backgroundedAt = nil
        screen = .signIn
    }
}

/// Refuses an account read that returns a different user from the one being unlocked.
struct ExpectedUserReader: AccountMetadataReader {
    let base: any AccountMetadataReader
    let userId: LowercaseUUID

    func readAccount() async throws -> AccountMetadata {
        let account = try await base.readAccount()
        guard account.userId == userId else { throw VaultProcedureError.accountChanged }
        return account
    }
}
