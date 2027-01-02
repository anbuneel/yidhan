import Foundation
import Observation

/// The app's sign-in and vault state: sign in, unlock with a passphrase or a recovery
/// key, lock, sign out, auto-lock.
///
/// It writes the account's key records in four places only, each through a store from the
/// gateway:
/// - after a passphrase unlock, the follow-ups the unlock returned: the legacy key-check
///   upgrade, then the migration of an account with no vault, in the web's order;
/// - after a recovery-key unlock, the re-wrap under the new passphrase;
/// - new account setup (169-5), through `accountSetupStore`;
/// - a recovery key made or replaced in the open app (`saveRecoveryKit`).
/// After a setup and a passphrase unlock it also leaves a marker for older apps, which holds
/// no key (`markMetadataMoved`).
/// The deletion request and cancel go through `deletion` (169-5).
/// An account with nothing to migrate and a current key check is never written to.
///
/// Without a connection it unlocks from a copy of the account's key records on this phone
/// (`KeyRecordCopy`). Before the next request goes out, the server is asked whether they
/// still hold (`confirmUnlock`, through `RequestGate`).
///
/// Every change of user or vault state bumps `epoch`, and every bump wipes the held
/// keys, the library, the follow-up tickets and the pending recovery keys. A sign-in or unlock that was started
/// under an older epoch drops its result when it finishes, so an unlock still running
/// when the reader signs out hands its keys to nobody. A store asks whether its epoch is
/// still current immediately before it writes.
@MainActor
@Observable
public final class AppSession {
    public enum Screen: Equatable, Sendable {
        /// No project URL or key in the build. No network call is made.
        case notConfigured
        /// Restoring a stored session at launch.
        case starting
        case signIn
        /// The server has answered that the account has no key anywhere: set it up here
        /// (169-5). The steps are `setupStep`.
        case setUp
        case locked
        /// A recovery key opened the vault. The keys are held back in `PendingRecovery`
        /// until a new passphrase is saved; `keyHolder` is empty.
        case newPassphrase
        case unlocked
    }

    /// Which form the unlock screen shows.
    public enum UnlockMethod: Equatable, Sendable {
        case passphrase
        case recoveryKey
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

    public private(set) var screen: Screen {
        didSet {
            // Leaving setup puts the suggested passphrase away, whichever way it left.
            if screen != .setUp { setupSuggestion = nil }
        }
    }
    public private(set) var user: SignedInUser? {
        didSet {
            // 169-5: a deletion step that started for one account never lands on another.
            guard oldValue != user else { return }
            accountGeneration += 1
            deletion.accountChanged(signedIn: user != nil)
        }
    }
    public private(set) var signInError: String?
    public private(set) var unlockNotice: UnlockNotice?
    /// A sign-in, an unlock or a new-passphrase save is running.
    public private(set) var isWorking = false
    /// The provider whose OAuth sign-in is running, for its button's "Redirecting...".
    /// `isWorking` is true too. Nil when none runs.
    public private(set) var oauthProvider: OAuthProvider?
    public private(set) var unlockMethod: UnlockMethod = .passphrase
    /// The account holds a recovery wrap, as of the read on reaching the unlock screen.
    /// Only for the wording: the recovery-key form is always offered, as on the web.
    public private(set) var hasRecoveryKey = false
    /// What the account's row says about its recovery key. Every read of the row sets it.
    public private(set) var recoveryKeyState: RecoveryKeyState = .unknown
    /// Moves when a write changes the recovery key, and with the account. A read that began
    /// before is not kept: it may show what was there before the write.
    @ObservationIgnored private var recoveryKeyReads = 0
    /// Making or replacing the recovery key, over the open library.
    public let recoveryKit = RecoveryKitModel()
    /// What the new-passphrase screen shows under its fields.
    public private(set) var newPassphraseError: String?
    /// Face ID (or Touch ID) offered on the unlock screen, for this user. Nil: no offer.
    /// It starts by itself once per arrival (`autoUnlockWithBiometricsIfDue`); after
    /// that, the reader taps it.
    public private(set) var biometricOffer: BiometricKind?
    /// "Use Face ID next time?", asked once per account on this device, after a
    /// passphrase unlock or a setup with the setting off. Nil: not asking.
    public private(set) var biometricInvite: BiometricKind?
    /// Why turning Face ID on from that question failed, shown once. Nil: nothing to say.
    public private(set) var biometricInviteNote: String?
    /// The settings row for Face ID unlock. Nil when no biometric support is attached.
    public private(set) var biometricSetting: BiometricSettingState?

    /// The open vault's keys. Tests assert on this, not on the screen.
    public let keyHolder = VaultKeyHolder()
    /// Advisory minimum iOS client version gate, shared with `NoteSyncHost` and `LetterSheetModel`.
    public let clientVersionGate: ClientVersionGate
    /// Non-nil when this build is confirmed below `schema_version.min_ios_version`.
    public private(set) var clientOutdated: (client: Int, min: Int)?
    /// True while a manual "Check again" of `min_ios_version` is running.
    public private(set) var isCheckingClientVersion = false
    @ObservationIgnored private var clientVersionObserver: UUID?
    /// The decrypted notes, for `.unlocked` only. Cleared on every way out of it.
    public let library = Library()
    public let autoLockAfter: Duration
    /// The auto-lock setting for an account (`AppSettings.autoLock(for:)`), nil for Off.
    /// Read each time the app goes to the background, so a change applies from the next
    /// time and never locks now. Unset, `autoLockAfter` applies.
    @ObservationIgnored public var autoLockSetting: (@MainActor (LowercaseUUID?) -> Duration?)?

    @ObservationIgnored private let gateway: (any AuthGateway)?
    /// Face ID unlock. Nil until `attachBiometric`, and in tests that do not need it.
    @ObservationIgnored private(set) var biometric: BiometricUnlock?
    /// Replacing the stored key after a passphrase unlock. Cancelled on the next epoch bump.
    @ObservationIgnored private var biometricTask: Task<Void, Never>?
    /// The copy of the key records on this phone. Nil: no unlock without a connection.
    @ObservationIgnored private let keyRecords: KeyRecordCopy?
    /// What the open vault was opened from without a connection, until the server has been
    /// asked about it. `requestGate` is closed as long as it is set. Cleared on the next
    /// epoch bump.
    @ObservationIgnored private(set) var unconfirmed: KeyRecords? {
        didSet {
            if unconfirmed == nil { gateway?.requestGate?.open() } else { gateway?.requestGate?.close(for: epoch) }
        }
    }
    /// The read of the account that asks about it, while it runs.
    @ObservationIgnored private var question: UnlockQuestion?
    /// The stored sign-in could not be read at launch, so whether someone is signed in is
    /// not known. Read again when the app comes to the front.
    @ObservationIgnored private var signInUnread = false
    /// Face ID starts by itself once per arrival at the unlock screen, at launch and
    /// after auto-lock, and on each return to the app while it is locked. Not right after
    /// Lock now (the reader just put it away), and not again after a prompt that was
    /// cancelled or failed until the next return. Every epoch bump clears it. Observed:
    /// the unlock screen hides the passphrase form while it is set (`biometricStarting`).
    private(set) var biometricAutoPromptDue = false
    /// The automatic start is running: the prompt, then the checks after it.
    private(set) var biometricAutoPromptRunning = false
    @ObservationIgnored private let puller: (any NotePuller)?
    /// The sync engine's owner (168-5). Nil until `attachSync`, and in tests that do not
    /// need it. It syncs the configured test account only.
    @ObservationIgnored public private(set) var sync: (any SessionSync)?
    @ObservationIgnored private let unlocker: Unlocker
    @ObservationIgnored private let now: @MainActor () -> ContinuousClock.Instant
    @ObservationIgnored private var epoch = 0 {
        didSet { dropEpochWork() }
    }
    /// The tickets of the follow-up running now. Wiped on the next epoch bump.
    @ObservationIgnored private(set) var followUp: PassphraseUnlock.FollowUp?
    /// The last follow-up run. The next one waits for it, so two never overlap.
    @ObservationIgnored private var followUpTask: Task<Void, Never>?
    /// Leaving the marker for older apps. Nobody but a test waits for it, and a lock does
    /// not stop it.
    @ObservationIgnored private var markerTask: Task<Void, Never>?
    /// Keys a recovery key opened, until a new passphrase is saved. Discarded on the
    /// next epoch bump.
    @ObservationIgnored private(set) var pendingRecovery: PendingRecovery? {
        didSet { if pendingRecovery !== oldValue { newPassphraseWriteSent = false } }
    }
    /// A new passphrase of this recovery went out, in this try or an earlier one, and may
    /// have landed. Until the recovery ends, no failure means "nothing has changed".
    @ObservationIgnored private var newPassphraseWriteSent = false
    @ObservationIgnored private var backgroundedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lockAfterThisBackground: Duration?
    /// Locks when the auto-lock time passes while the app still runs in the background.
    @ObservationIgnored private var autoLockTimer: Task<Void, Never>?
    /// The vault locked in the background, before the app came back.
    @ObservationIgnored private var lockedInBackground = false
    /// Asks iOS to wake the app for the auto-lock. Set by the app; nil in tests that do
    /// not need it.
    @ObservationIgnored public var autoLockWake: (any AutoLockWake)?
    /// Waits out the auto-lock time. Tests replace it. The clock counts while the device
    /// sleeps.
    @ObservationIgnored var waitForAutoLock: @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0, clock: .continuous)
    }
    @ObservationIgnored private var lockouts: [LowercaseUUID: Lockout] = [:]
    @ObservationIgnored private var hasStarted = false
    /// The server sign-out still running. A sign-in waits for it, so a late global
    /// logout cannot end the session that sign-in creates.
    @ObservationIgnored private var pendingSignOut: Task<Void, Never>?
    /// The epoch the running OAuth sign-in started under. A bump past it ends the flow in
    /// the gateway, so a late result is dropped there too.
    @ObservationIgnored private var oauthEpoch: Int?

    // MARK: Account setup and deletion state (169-5)

    /// The step the setup screen shows.
    public private(set) var setupStep: SetupStep = .passphrase {
        didSet {
            // Leaving step 1 puts the suggested passphrase away, with or without a view.
            if setupStep != .passphrase { setupSuggestion = nil }
        }
    }
    /// Step 2 for a suggested passphrase: which words to type, from 0. Nil otherwise.
    public var setupWordPositions: [Int]? { setupWordCheck?.positions }
    /// The suggested passphrase while step 2 checks it. A secret, like `setupSuggestion`, and
    /// gone on every epoch bump.
    @ObservationIgnored private(set) var setupWordCheck: SetupWordCheck?
    /// The recovery key, grouped, while step 2 shows it and checks it. Nil otherwise.
    /// Only on screen: never stored, logged or put in an error.
    public private(set) var setupRecoveryKey: String?
    /// What the setup screen shows under its fields.
    public private(set) var setupError: String?
    /// A setup write went out. It may have landed, so Back is closed.
    public private(set) var setupWriteSent = false
    /// Step 1's suggested passphrase, while step 1 is up. A secret: only on screen,
    /// never stored, logged, sent or put in an error. Gone on every epoch bump (lock,
    /// auto-lock, sign-out, Continue), and whenever the screen leaves `.setUp`.
    /// Settable from tests only (`internal`).
    public internal(set) var setupSuggestion: String?
    /// Draws a suggestion. Tests replace it.
    @ObservationIgnored var makeSuggestion: () -> String? = { PassphraseSuggestion.make() }
    /// The setup between step 1 and the write's read-back. Discarded on every epoch bump.
    @ObservationIgnored private(set) var accountSetup: AccountSetup?
    /// Bumped whenever `user` changes, a sign-out included. A deletion step compares it.
    @ObservationIgnored private(set) var accountGeneration = 0
    /// The deletion status, request and cancel, and "Welcome back".
    public let deletion: AccountDeletionModel
    /// The account export's server read (173-2). Nil without a gateway.
    public var accountExportReader: (any AccountExportReader)? { gateway?.accountExport }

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
    ///   - keyRecords: the copy of the key records. Nil: no unlock without a connection.
    public convenience init(
        gateway: (any AuthGateway)?,
        keyRecords: KeyRecordCopy? = nil,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        autoLockAfter: Duration = AppSession.defaultAutoLockAfter,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.init(
            gateway: gateway,
            keyRecords: keyRecords,
            clientVersionGate: clientVersionGate,
            autoLockAfter: autoLockAfter,
            now: now
        ) { passphrase, reader in
            try await PassphraseUnlock.unlock(passphrase: passphrase, reader: reader)
        }
    }

    init(
        gateway: (any AuthGateway)?,
        keyRecords: KeyRecordCopy? = nil,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        autoLockAfter: Duration = AppSession.defaultAutoLockAfter,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now },
        unlocker: @escaping Unlocker
    ) {
        self.gateway = gateway
        self.keyRecords = keyRecords
        self.clientVersionGate = clientVersionGate
        clientOutdated = clientVersionGate.outdatedVersions
        puller = gateway?.notePuller
        self.autoLockAfter = autoLockAfter
        self.now = now
        self.unlocker = unlocker
        deletion = AccountDeletionModel(gateway: gateway?.accountDeletion)
        screen = gateway == nil ? .notConfigured : .starting
        deletion.session = self
        recoveryKit.session = self
        keyRecords?.user = { [weak self] in self?.user?.id }
        clientVersionObserver = clientVersionGate.observe { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.clientOutdated = self.clientVersionGate.outdatedVersions
            }
        }
        gateway?.requestGate?.connect { [weak self] unlock in
            // With no session left nobody can ask, and nothing may go out.
            guard let self else { throw CancellationError() }
            try await self.confirmUnlock(unlock)
        }
    }

    deinit {
        if let id = clientVersionObserver {
            clientVersionGate.removeObserver(id)
        }
    }

    /// Reads `schema_version.min_ios_version` in a separate fail-open request and updates
    /// `clientVersionGate`. Never caches `.ok` forever.
    @discardableResult
    public func refreshClientVersion() async -> ClientVersionStatus {
        guard let gateway else { return clientVersionGate.status }
        let read = await gateway.readMinIosVersion()
        let status = clientVersionGate.apply(read)
        clientOutdated = clientVersionGate.outdatedVersions
        return status
    }

    /// Manual "Check again" for the setup update-required screen.
    public func recheckClientVersion() async {
        guard !isCheckingClientVersion else { return }
        isCheckingClientVersion = true
        defer { isCheckingClientVersion = false }
        _ = await refreshClientVersion()
    }

    // MARK: The account

    /// Every read of the account goes through here, so the copy of the key records and
    /// `recoveryKeyState` follow what the server says.
    private func accountReader(_ gateway: any AuthGateway) -> any AccountMetadataReader {
        NotingReader(base: keyRecords?.keeping(gateway.metadataReader) ?? gateway.metadataReader, note: noting())
    }

    private func noting() -> @Sendable (AccountMetadata) async -> Void {
        let started = recoveryKeyReads
        return { [weak self] account in await self?.noteRecoveryKey(in: account, readSince: started) }
    }

    private func metadataStore(_ gateway: any AuthGateway, for userId: LowercaseUUID, mayWrite: @escaping @Sendable () async -> Bool) -> (any AccountMetadataStore)? {
        let base = keyRecords.map { $0.keeping(mayWrite: mayWrite) { gateway.metadataStore(for: userId, mayWrite: $0) } }
            ?? gateway.metadataStore(for: userId, mayWrite: mayWrite)
        return base.map { NotingStore(base: $0, note: noting()) }
    }

    private func accountSetupStore(_ gateway: any AuthGateway, for userId: LowercaseUUID, mayWrite: @escaping @Sendable () async -> Bool) -> (any AccountMetadataStore)? {
        let base = keyRecords.map { $0.keeping(mayWrite: mayWrite) { gateway.accountSetupStore(for: userId, mayWrite: $0) } }
            ?? gateway.accountSetupStore(for: userId, mayWrite: mayWrite)
        return base.map { NotingStore(base: $0, note: noting()) }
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
                // Nobody is signed in, so no stored key has a use. The local database
                // stays: a session the server refused may have left unsent words in it,
                // and only an explicit sign-out deletes them (168-5 review).
                biometric?.deleteAll()
                keyRecords?.forget()
                screen = .signIn
            }
        } catch AuthGatewayError.storedSignInUnreadable {
            guard epoch == started else { return }
            // Not a sign-out: nothing is deleted.
            signInUnread = true
            screen = .signIn
        } catch {
            guard epoch == started else { return }
            // A rejected session is already cleared by the gateway. Any other failure
            // also lands on sign-in; a new sign-in replaces whatever is stored.
            showSignIn()
        }
    }

    /// The app is in front again after a launch that could not read the stored sign-in.
    private func readSignInAgain() {
        guard signInUnread, screen == .signIn, !isWorking else { return }
        signInUnread = false
        hasStarted = false
        screen = .starting
        Task { await start() }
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

    /// Google or GitHub sign-in, in a browser sheet. The same rules as `signIn(email:password:)`:
    /// only from the sign-in screen, one at a time, a result that arrives after the epoch
    /// moved is dropped, and a finished sign-in lands on the unlock screen (or setup) like a password sign-in. It never unlocks anything.
    ///
    /// Closing the sheet returns to the sign-in screen with nothing said and counts toward
    /// nothing. A lock, an auto-lock, a sign-out or anything else that moves the epoch
    /// while the sheet is up ends the flow in the gateway (`cancelOAuthSignIn`).
    public func signIn(with provider: OAuthProvider) async {
        guard let gateway, screen == .signIn, !isWorking else { return }
        signInError = nil

        epoch += 1
        let started = epoch
        isWorking = true
        oauthProvider = provider
        oauthEpoch = started
        if let pendingSignOut {
            await pendingSignOut.value
            guard epoch == started else { return }
        }
        let result: Result<SignedInUser, any Error>
        do {
            result = .success(try await gateway.signIn(with: provider))
        } catch {
            result = .failure(error)
        }
        guard epoch == started else { return }
        oauthEpoch = nil
        oauthProvider = nil
        isWorking = false

        switch result {
        case .success(let signedIn):
            await enterLocked(signedIn)
        case .failure(OAuthSignInError.cancelled):
            break
        case .failure(let error):
            signInError = SignInErrorText.text(for: error)
        }
    }

    /// A URL the system opened the app with. Ignored, always.
    ///
    /// The OAuth callback reaches the sign-in only through the browser sheet that asked
    /// for it (`WebAuthenticationSession`), never through here. So a callback that comes
    /// this way, from another app, a link, or a sheet the app no longer waits for, is
    /// never exchanged: it changes no screen, no session and no key, and sends nothing.
    public func handleOpenURL(_ url: URL) {}

    /// The sign-out confirmation on screen, with what this phone would lose. Nil when no
    /// confirmation shows. Dropped on every epoch bump, so a confirmation never outlives
    /// the screen it was asked from.
    public private(set) var signOutConfirmation: UnsentWork?
    /// The epoch the confirmation was asked under.
    @ObservationIgnored private var signOutConfirmationEpoch: Int?
    /// Saves the open note screens to the local store, so words still on screen are
    /// counted before an explicit sign-out. Set by the app; a save that fails keeps the
    /// words as a kept draft, which is counted too.
    @ObservationIgnored public var saveOpenNotes: (@MainActor () -> Void)?

    /// The reader's own Sign out, from every screen that offers it. When this phone holds
    /// work the server does not (`UnsentWork`), it asks first and changes nothing else;
    /// otherwise it signs out as `signOut` does.
    public func requestSignOut() async {
        guard gateway != nil, screen != .notConfigured, screen != .signIn else { return }
        if screen == .unlocked { saveOpenNotes?() }
        let work: UnsentWork = if let user, let sync { sync.unsentWork(for: user.id) } else { .nothing }
        guard work.needsConfirmation else {
            await signOut()
            return
        }
        signOutConfirmation = work
        signOutConfirmationEpoch = epoch
    }

    /// "Sign out anyway". Signs out only while the confirmation asked under this epoch
    /// is still on screen; anything since (a lock, a refused session, another sign-in)
    /// drops it, and then this does nothing.
    public func confirmSignOut() async {
        guard signOutConfirmation != nil, signOutConfirmationEpoch == epoch else {
            cancelSignOut()
            return
        }
        cancelSignOut()
        await signOut()
    }

    /// Cancel: the confirmation goes, and nothing else changes.
    public func cancelSignOut() {
        signOutConfirmation = nil
        signOutConfirmationEpoch = nil
    }

    /// Clears the keys and the screen first, then ends the session on the server. A
    /// sign-in started meanwhile waits until the server sign-out has finished. Asks
    /// nothing: the reader's own Sign out goes through `requestSignOut`; account
    /// deletion calls this directly.
    public func signOut() async {
        guard let gateway, screen != .notConfigured else { return }
        showSignIn(clearingLocalData: true)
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
        let reader = UnlockReader(base: ExpectedUserReader(base: accountReader(gateway), userId: user.id), copy: keyRecords)
        // Argon2id runs once or twice inside; keep it off the main actor.
        let unlocker = self.unlocker
        let result: Result<PassphraseUnlock.Outcome, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try await unlocker(passphrase, reader))
            } catch {
                return .failure(error)
            }
        }.value

        // Locked, signed out or switched user while it ran: the result goes nowhere, and
        // its keys are wiped first. Each of those reset `isWorking` itself.
        guard epoch == started else { return Self.discard(result) }
        isWorking = false
        guard screen == .locked, self.user == user else { return Self.discard(result) }

        switch result {
        case .success(.unlocked(let unlocked)):
            let copy = reader.usedCopy
            open(unlocked.keys, for: user, from: copy)
            guard copy == nil else {
                // All of what follows needs the server's own records. It is not made up for
                // later: the next unlock with a connection offers it again.
                unlocked.followUp.wipe()
                return
            }
            runFollowUps(unlocked.followUp, passphrase: passphrase, userId: user.id, epoch: started)
            markMetadataMoved(for: user.id)
            refreshBiometricKey(for: user.id, epoch: started)
            inviteBiometric(for: user.id)
        case .success(.wrongPassphrase):
            recordFailedAttempt(for: user.id, isOffline: reader.usedCopy != nil)
        case .failure(let error):
            await handleUnlockFailure(error)
        }
    }

    /// Hands checked keys to the app after a passphrase or Face ID unlock. `copy`: what they
    /// were checked against without a connection. The caller has checked the epoch, the
    /// screen and the user, with no await since.
    private func open(_ keys: MasterKey, for user: SignedInUser, from copy: KeyRecords?) {
        lockouts[user.id] = nil
        // Before the keys are held: nothing may go out before the server has been asked.
        unconfirmed = copy
        keyHolder.hold(keys, for: user.id)
        biometricOffer = nil
        screen = .unlocked
        startSyncIfAllowed()
    }

    /// After an unlock from the copy: asks the server whether its records still hold.
    /// Returns when they do, and at once when nothing is to be asked. Requests that wait
    /// share one read.
    ///
    /// When the passphrase or the key was changed on another device, the vault locks, which
    /// saves the words on screen first, and the copy and the Face ID key go. What waits to
    /// be sent stays queued.
    ///
    /// Throws `CancellationError` when the unlock with that epoch is over, and the error of
    /// the read when the server could not be asked. The vault then stays open.
    private func confirmUnlock(_ unlock: Int) async throws {
        guard epoch == unlock else { throw CancellationError() }
        guard unconfirmed != nil else { return }
        let question = self.question ?? ask()
        switch await question.value() {
        case .stands:
            // The answer was about this unlock: another one has another question.
            guard epoch == unlock else { throw CancellationError() }
        case .ended:
            throw CancellationError()
        case .failed(let error):
            throw error
        }
    }

    private func ask() -> UnlockQuestion {
        let question = UnlockQuestion()
        self.question = question
        let started = epoch
        Task {
            let answer = await askNow(started)
            if self.question === question { self.question = nil }
            question.finish(answer)
        }
        return question
    }

    private func askNow(_ started: Int) async -> UnlockQuestion.Answer {
        guard let gateway, let user else { return .ended }
        let fresh: AccountMetadata
        do {
            fresh = try await ExpectedUserReader(base: accountReader(gateway), userId: user.id).readAccount()
        } catch {
            guard epoch == started else { return .ended }
            guard case AuthGatewayError.sessionRejected = error else { return .failed(error) }
            showSignIn()
            return .ended
        }
        guard epoch == started, let records = unconfirmed, let keys = keyHolder.keys, keyHolder.userId == user.id else { return .ended }
        if records.stillHold(keys, fresh: fresh) {
            unconfirmed = nil
            return .stands
        }
        biometric?.deleteItem(for: user.id)
        // In the background the offer waits for the return, as after an auto-lock there.
        if backgroundedAt != nil { lockedInBackground = true }
        lock(reason: .manual)
        keyRecords?.forget()
        unlockNotice = .message(UnlockCopy.changedElsewhere)
        return .ended
    }

    /// Asks with nothing to send: the app is back in front.
    private func confirmUnlockIfNeeded() {
        guard unconfirmed != nil else { return }
        let unlock = epoch
        Task { try? await confirmUnlock(unlock) }
    }

    private static func discard(_ result: Result<PassphraseUnlock.Outcome, any Error>) {
        if case .success(.unlocked(let unlocked)) = result {
            unlocked.keys.wipe()
            unlocked.followUp.wipe()
        }
    }

    /// "Lock now". Keeps the user signed in. Also ends a recovery that has not saved its
    /// new passphrase. Keeps the Face ID item: with Face ID on, the next unlock is a
    /// glance, as after auto-lock (`DECISIONS.md`, 2026-12-15). Sign-out deletes it.
    public func lock() {
        lock(reason: .manual)
    }

    /// Why the vault locked. Both keep the Face ID item. Unlike the web, where a manual
    /// lock clears the remembered key, a phone's Lock now is how it is put away. Only
    /// an auto-lock starts Face ID by itself on the spot: after Lock now the app is still
    /// in front, so it waits for a tap or the next return to the app.
    enum LockReason {
        case manual
        case autoLock
    }

    func lock(reason: LockReason) {
        guard screen == .unlocked || screen == .locked || screen == .newPassphrase else { return }
        epoch += 1
        keyHolder.clear()
        library.clear()
        isWorking = false
        unlockNotice = nil
        newPassphraseError = nil
        unlockMethod = .passphrase
        screen = .locked
        biometricAutoPromptDue = reason == .autoLock
        offerBiometricAfterLock()
    }

    // MARK: Follow-ups

    /// Runs the tickets a passphrase unlock returned, after the keys are held: the
    /// legacy key-check upgrade first, then the migration, as on the web, where the
    /// upgrade starts inside the unlock and the migration after it commits.
    ///
    /// The user stays unlocked whatever happens here. A failed or interrupted run writes
    /// nothing or a complete value, shows nothing, and is offered again by the next
    /// passphrase unlock, as on the web. Every ticket is wiped when its run ends, and all
    /// of them on the next epoch bump (lock, auto-lock, sign-out, a new sign-in).
    private func runFollowUps(_ followUp: PassphraseUnlock.FollowUp, passphrase: String, userId: LowercaseUUID, epoch started: Int) {
        guard
            let gateway,
            !clientVersionGate.blocksSends,
            followUp.migration != nil || followUp.legacyKeyCheckUpgrade != nil
        else {
            followUp.wipe()
            return
        }
        let gate = clientVersionGate
        let mayWrite: @Sendable () async -> Bool = { [weak self] in
            guard !gate.blocksSends else { return false }
            return await self?.isCurrent(started) ?? false
        }
        guard
            let upgradeStore = metadataStore(gateway, for: userId, mayWrite: mayWrite),
            let migrationStore = metadataStore(gateway, for: userId, mayWrite: mayWrite)
        else {
            // A gateway that cannot write: nothing to run.
            followUp.wipe()
            return
        }
        self.followUp = followUp
        let previous = followUpTask
        followUpTask = Task.detached(priority: .utility) {
            // Never two runs at once. The earlier one has ended or been wiped by the
            // time this starts, and this one reads fresh before it writes.
            await previous?.value
            // Skip background vault migration and key-check upgrade silently on an outdated
            // client; the unlock itself still succeeds.
            if gate.blocksSends {
                followUp.wipe()
                return
            }
            let versionRead = await gateway.readMinIosVersion()
            if ClientVersionGuard.blocksSends(gate.apply(versionRead)) {
                followUp.wipe()
                return
            }
            if let ticket = followUp.legacyKeyCheckUpgrade, await mayWrite() {
                _ = try? await LegacyKeyCheckUpgrade.upgrade(ticket, store: upgradeStore)
            }
            followUp.legacyKeyCheckUpgrade?.wipe()
            if let ticket = followUp.migration, await mayWrite() {
                if !gate.blocksSends {
                    let migrationRead = await gateway.readMinIosVersion()
                    if !ClientVersionGuard.blocksSends(gate.apply(migrationRead)) {
                        _ = try? await VaultMigration.migrate(ticket, passphrase: passphrase, store: migrationStore)
                    }
                }
            }
            followUp.wipe()
        }
    }

    private func isCurrent(_ started: Int) -> Bool {
        epoch == started
    }

    /// Waits for the follow-up run and the marker, if any. For tests.
    func followUpsFinished() async {
        await followUpTask?.value
        await markerTask?.value
    }

    /// The account's row is stored: leaves the marker for older apps in `user_metadata`. One
    /// that was lost follows at the next passphrase unlock.
    private func markMetadataMoved(for userId: LowercaseUUID) {
        guard let gateway, !clientVersionGate.blocksSends else { return }
        let gate = clientVersionGate
        let previous = followUpTask
        markerTask = Task {
            await previous?.value
            guard !gate.blocksSends else { return }
            await gateway.markMetadataMoved(for: userId)
        }
    }

    /// What every epoch bump ends: the held keys, the library, the follow-up tickets and
    /// the pending recovery keys. No bump happens while the vault should stay open, so
    /// every way out of `.unlocked` and every new sign-in or unlock attempt starts clean.
    private func dropEpochWork() {
        if signOutConfirmation != nil || signOutConfirmationEpoch != nil { cancelSignOut() }
        if let oauthEpoch, oauthEpoch != epoch {
            self.oauthEpoch = nil
            oauthProvider = nil
            gateway?.cancelOAuthSignIn()
        }
        // Clearing a held key first runs its will-clear observers, in order: the sync
        // session's stop (it registered at unlock, so it runs first: no request, pull or
        // push of the closing vault starts after it), then the open note's flush, while
        // the key still encrypts. Then the sync closes its database, whether or not a key
        // was held (168-5).
        keyHolder.clear()
        sync?.vaultClosing()
        library.clear()
        if let followUp {
            self.followUp = nil
            followUp.wipe()
        }
        followUpTask?.cancel()
        biometricTask?.cancel()
        biometricTask = nil
        unconfirmed = nil
        // Whoever waits for it is told at once. The read may go on: ending it could lose a
        // token refresh on its way.
        question?.finish(.ended)
        question = nil
        biometricAutoPromptDue = false
        biometricInvite = nil
        biometricInviteNote = nil
        if biometricSetting?.isWorking == true { biometricSetting?.isWorking = false }
        if let pending = pendingRecovery {
            pendingRecovery = nil
            Task { await pending.discard() }
        }
        recoveryKit.vaultLocked()
        dropSetupWork()
        dropDeletionFlow()
    }

    // MARK: Recovery key

    /// Shows the recovery-key form on the unlock screen.
    public func useRecoveryKey() {
        guard screen == .locked, !isWorking else { return }
        unlockNotice = nil
        unlockMethod = .recoveryKey
    }

    /// Back to the passphrase form.
    public func usePassphrase() {
        guard screen == .locked, !isWorking else { return }
        unlockNotice = nil
        unlockMethod = .passphrase
    }

    /// Opens the vault with a recovery key (`unlockWithRecoveryKey` on the web). On
    /// success the keys stay in `PendingRecovery`, `keyHolder` stays empty, and the
    /// screen asks for a new passphrase. Writes nothing. The caller has already taken
    /// the text out of the field and cleared it.
    public func unlock(recoveryKey: String) async {
        guard let gateway, screen == .locked, unlockMethod == .recoveryKey, let user, !isWorking else { return }
        unlockNotice = nil
        guard !recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        epoch += 1
        let started = epoch
        isWorking = true
        let reader = ExpectedUserReader(base: accountReader(gateway), userId: user.id)
        let result: Result<RecoveryUnlock.Outcome, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                // Not a recovery key at all: say so without a read.
                guard RecoveryKey(text: recoveryKey) != nil else { return .success(.invalidKey) }
                // The web passes the metadata it holds as the fallback; this reads it.
                let cached = try await reader.readAccount()
                return .success(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKey, cached: cached, reader: reader))
            } catch {
                return .failure(error)
            }
        }.value

        guard epoch == started, screen == .locked, self.user == user else {
            if case .success(.opened(let pending)) = result { await pending.discard() }
            return
        }
        isWorking = false

        switch result {
        case .success(.opened(let pending)):
            pendingRecovery = pending
            newPassphraseError = nil
            screen = .newPassphrase
        case .success(.invalidKey):
            unlockNotice = .message(RecoveryCopy.invalidKey)
        case .success(.wrongKey):
            unlockNotice = .message(RecoveryCopy.wrongKey)
        case .success(.unavailable):
            unlockNotice = .message(RecoveryCopy.noRecoveryKey)
        case .failure(AuthGatewayError.sessionRejected):
            showSignIn()
        case .failure(AuthGatewayError.keyNotInTable):
            unlockNotice = .message(UnlockCopy.keyNotInTable)
        case .failure:
            // Never echo the error: nothing about the key belongs on screen.
            unlockNotice = .message(RecoveryCopy.unlockFailed)
        }
    }

    /// Saves a new passphrase after a recovery-key unlock (`setPassphraseAfterRecovery`
    /// on the web), then unlocks. The re-wrap is one write, confirmed by a read-back
    /// before any key reaches `keyHolder`. On failure the recovery stays pending, so
    /// the user can try again or cancel.
    public func saveNewPassphrase(_ passphrase: String, confirmation: String) async {
        guard let gateway, screen == .newPassphrase, let user, let pending = pendingRecovery, !isWorking else { return }
        newPassphraseError = nil
        if let violation = PassphrasePolicy.validate(passphrase) {
            newPassphraseError = violation.message
            return
        }
        // The web compares with `!==`: code unit for code unit.
        guard passphrase.utf16.elementsEqual(confirmation.utf16) else {
            newPassphraseError = RecoveryCopy.mismatch
            return
        }
        let started = epoch
        let mayWrite: @Sendable () async -> Bool = { [weak self] in
            await self?.isCurrent(started) ?? false
        }
        guard let base = metadataStore(gateway, for: user.id, mayWrite: mayWrite) else {
            newPassphraseError = RecoveryCopy.mayNotHaveSaved
            return
        }
        let store = WriteTrackingStore(base: base)
        // The re-wrap raises `keyCheckVersion`. Delete the stored Face ID key before the
        // write can go out, so no outcome (a lost read-back, a lock meanwhile) leaves an
        // out-of-date key behind. The copy of the key records goes too, right before the
        // write is sent (`KeyRecordCopy`). The key is not replaced; the next
        // passphrase unlock stores it again. A failed delete is retried, and nothing is
        // offered until it succeeds.
        biometric?.deleteItem(for: user.id)
        biometricOffer = nil
        isWorking = true
        let result: Result<MasterKey, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try await pending.setPassphrase(passphrase, store: store))
            } catch {
                return .failure(error)
            }
        }.value

        let writeSent = await store.writeAttempted
        guard epoch == started, screen == .newPassphrase, self.user == user, pendingRecovery === pending else {
            // Locked, signed out or cancelled meanwhile. Those reset `isWorking`.
            if case .success(let keys) = result { keys.wipe() }
            return
        }
        isWorking = false
        if writeSent { newPassphraseWriteSent = true }

        switch result {
        case .success(let keys):
            // No await between the checks above and `hold`, so a lock cannot slip in.
            pendingRecovery = nil
            Task { await pending.discard() }
            lockouts[user.id] = nil
            keyHolder.hold(keys, for: user.id)
            unlockMethod = .passphrase
            screen = .unlocked
            startSyncIfAllowed()
        case .failure(AuthGatewayError.sessionRejected):
            showSignIn()
        case .failure(let error):
            // After a write went out, no failure means "nothing changed": the re-wrap
            // may be on the server, and a later read-back, or a later try, may be what
            // failed.
            if case AuthGatewayError.network = error, newPassphraseWriteSent {
                newPassphraseError = RecoveryCopy.mayNotHaveSaved
            } else {
                newPassphraseError = Self.newPassphraseText(for: error)
            }
        }
    }

    /// Leaves the new-passphrase screen without saving. Nothing on the server changed.
    public func cancelRecovery() {
        guard screen == .newPassphrase, !isWorking else { return }
        epoch += 1
        newPassphraseError = nil
        unlockNotice = nil
        unlockMethod = .passphrase
        screen = .locked
        refreshBiometricOffer()
    }

    // MARK: Making a recovery key

    /// Reads the account again for `recoveryKeyState`, as Settings opens. Without a
    /// connection it stays as it was.
    public func refreshRecoveryKeyState() async {
        guard let gateway, screen == .unlocked, let user else { return }
        let started = epoch
        do {
            try await confirmUnlock(started)
            // A migration this unlock started is about to change the answer.
            await followUpTask?.value
            guard epoch == started else { return }
            _ = try await ExpectedUserReader(base: accountReader(gateway), userId: user.id).readAccount()
        } catch AuthGatewayError.sessionRejected {
            guard epoch == started else { return }
            showSignIn()
        } catch {}
    }

    /// Makes a recovery key for the open vault (`prepareRecoveryKit` on the web). Writes
    /// nothing. Throws before any key exists when the account cannot take one.
    func makeRecoveryKit(replacingExisting: Bool) async throws -> RecoveryKit {
        guard let gateway, screen == .unlocked, let user, keyHolder.userId == user.id else { throw VaultProcedureError.discarded }
        let started = epoch
        do {
            // After an unlock from the copy, the server must confirm the key first.
            try await confirmUnlock(started)
            // A migration this unlock started makes the vault the key goes into.
            await followUpTask?.value
            guard epoch == started else { throw VaultProcedureError.discarded }
            _ = await refreshClientVersion()
            guard epoch == started, let keys = keyHolder.keys, keyHolder.userId == user.id else { throw VaultProcedureError.discarded }
            let kit = try await RecoveryKit.prepare(
                keys: keys,
                userId: user.id,
                replacingExisting: replacingExisting,
                reader: ExpectedUserReader(base: accountReader(gateway), userId: user.id),
                clientVersionGate: clientVersionGate
            )
            guard epoch == started else {
                await kit.discard()
                throw VaultProcedureError.discarded
            }
            return kit
        } catch AuthGatewayError.sessionRejected {
            if epoch == started { showSignIn() }
            throw AuthGatewayError.sessionRejected
        }
    }

    /// Saves it, in one write that a lock or a sign-out stops. `writeSent`: it went out, so a
    /// failure does not mean that nothing changed.
    func saveRecoveryKit(_ kit: RecoveryKit) async -> (error: (any Error)?, writeSent: Bool) {
        guard let gateway, screen == .unlocked, let user, keyHolder.userId == user.id else { return (VaultProcedureError.discarded, false) }
        let started = epoch
        _ = await refreshClientVersion()
        let gate = clientVersionGate
        let mayWrite: @Sendable () async -> Bool = { [weak self] in
            guard !gate.blocksSends else { return false }
            return await self?.isCurrent(started) ?? false
        }
        guard epoch == started, let base = metadataStore(gateway, for: user.id, mayWrite: mayWrite) else {
            return (VaultProcedureError.discarded, false)
        }
        let store = WriteTrackingStore(base: base)
        do {
            try await kit.commit(store: store)
            // Also when a lock came meanwhile: the key is saved.
            if self.user == user { setRecoveryKeyState(.present) }
            return (nil, true)
        } catch {
            let writeSent = await store.writeAttempted
            if epoch == started, case AuthGatewayError.sessionRejected = error { showSignIn() }
            return (error, writeSent)
        }
    }

    /// `resetErrorMessage` in `RecoveryPassphraseReset.tsx`.
    static func newPassphraseText(for error: any Error) -> String {
        switch error {
        case let violation as PassphrasePolicy.Violation:
            return violation.message
        case AuthGatewayError.network:
            return RecoveryCopy.offline
        case VaultProcedureError.changedElsewhere, VaultProcedureError.accountChanged:
            return RecoveryCopy.changedElsewhere
        default:
            return RecoveryCopy.mayNotHaveSaved
        }
    }

    // MARK: Face ID

    /// Attaches Face ID unlock. Call once, before `start()`. On the first launch after
    /// an install it deletes every stored item first, the copy of the key records included.
    public func attachBiometric(_ biometric: BiometricUnlock) {
        guard self.biometric == nil else { return }
        self.biometric = biometric
        biometric.sweepAfterInstall(alsoDeleting: { keyRecords?.sweepAfterInstall() ?? true })
        refreshBiometricSetting()
        if screen == .locked { refreshBiometricOffer() }
    }

    /// Starts Face ID once, when the unlock screen is in front and the app is active:
    /// at launch and after auto-lock. A no-op otherwise, and after the first call until
    /// the next arrival, so a cancelled or failed prompt leaves the reader to tap.
    public func autoUnlockWithBiometricsIfDue() async {
        guard
            biometricAutoPromptDue, screen == .locked, unlockMethod == .passphrase,
            biometricOffer != nil, !isWorking, lockoutSecondsRemaining == nil
        else { return }
        biometricAutoPromptRunning = true
        biometricAutoPromptDue = false
        defer { biometricAutoPromptRunning = false }
        await unlockWithBiometrics()
    }

    /// The unlock screen shows only the Face ID button and "Use your passphrase": Face ID
    /// is about to start by itself, or is running from that start. Without this, the
    /// passphrase form drew for a moment before the prompt covered it. A tapped prompt
    /// keeps the full form; a cancel, a failure or a lockout brings it back.
    public var biometricStarting: Bool {
        screen == .locked && unlockMethod == .passphrase && biometricOffer != nil
            && lockoutSecondsRemaining == nil
            && (biometricAutoPromptDue || biometricAutoPromptRunning)
    }

    /// "Use your passphrase" on the Face ID wait: shows the form. Face ID does not start
    /// by itself until the next return to the app; its button still works.
    public func usePassphraseInsteadOfBiometric() {
        biometricAutoPromptDue = false
    }

    /// "Use Face ID next time?", as the library opens after a passphrase unlock or a setup.
    private func inviteBiometric(for userId: LowercaseUUID) {
        if let biometric, biometric.mayInvite(for: userId) { biometricInvite = biometric.kind }
    }

    /// The answer to "Use Face ID next time?". Either way it is not asked again on this
    /// device. Yes turns the setting on the same way settings does, prompt included; a
    /// failure leaves it off and says why in `biometricInviteNote`.
    public func answerBiometricInvite(useBiometric: Bool) async {
        guard let biometric, let user, screen == .unlocked, biometricInvite != nil else { return }
        biometricInvite = nil
        biometric.markInvited(for: user.id)
        guard useBiometric, !biometric.isOn(for: user.id) else { return }
        let started = epoch
        await setBiometricUnlock(true)
        guard epoch == started, screen == .unlocked, biometricSetting?.isOn != true else { return }
        biometricInviteNote = biometricSetting?.note
    }

    public func dismissBiometricInviteNote() {
        biometricInviteNote = nil
    }

    /// Unlocks with the key stored behind Face ID: the reader's tap, or
    /// `autoUnlockWithBiometricsIfDue`.
    ///
    /// The key goes through the same path as a passphrase unlock: a new epoch, a result
    /// dropped and wiped if the epoch, the screen or the user changed, and `hold` only
    /// after the key check. A read of the account made after the prompt decides (key check,
    /// then `keyCheckVersion`). Without a connection the copy on this phone stands in for
    /// it; without a copy nothing opens, and the item stays. Writes
    /// nothing, runs no follow-up, and holds no passphrase. No outcome counts toward the
    /// passphrase lockout.
    public func unlockWithBiometrics() async {
        guard
            let gateway, let biometric, screen == .locked, unlockMethod == .passphrase,
            let user, !isWorking, let kind = biometricOffer
        else { return }
        unlockNotice = nil
        epoch += 1
        let started = epoch
        isWorking = true

        let read = await biometric.readKey(for: user.id)
        guard epoch == started, screen == .locked, self.user == user else {
            if case .key(let keys, _) = read { keys.wipe() }
            return
        }

        guard case .key(let keys, let info) = read else {
            isWorking = false
            handleBiometricReadFailure(read, kind: kind, userId: user.id)
            return
        }

        let reader = UnlockReader(base: ExpectedUserReader(base: accountReader(gateway), userId: user.id), copy: keyRecords)
        let account: AccountMetadata
        do {
            account = try await reader.readAccount()
        } catch {
            keys.wipe()
            guard epoch == started else { return }
            isWorking = false
            switch error {
            case AuthGatewayError.sessionRejected:
                showSignIn()
            case is CancellationError:
                break
            case AuthGatewayError.network:
                unlockNotice = .message(UnlockCopy.network)
            case AuthGatewayError.keyNotInTable:
                unlockNotice = .message(UnlockCopy.keyNotInTable)
            default:
                unlockNotice = .message(UnlockCopy.generic)
            }
            return
        }
        // Locked, signed out or switched user during the read: drop the key.
        guard epoch == started, screen == .locked, self.user == user else {
            keys.wipe()
            return
        }
        isWorking = false

        switch BiometricUnlock.decide(keys: keys, userId: user.id, info: info, account: account) {
        case .unlock:
            // No await between the checks above and this.
            open(keys, for: user, from: reader.usedCopy)
        case .stale, .keyCheckFailed:
            keys.wipe()
            biometric.deleteItem(for: user.id)
            biometricOffer = nil
            unlockNotice = .message(BiometricCopy.needsPassphrase(kind))
        }
    }

    private func handleBiometricReadFailure(_ read: BiometricKeyRead, kind: BiometricKind, userId: LowercaseUUID) {
        switch read {
        case .key:
            return
        case .prompt(.cancelled), .prompt(.success):
            // Back to the passphrase form, with nothing said and nothing counted.
            return
        case .prompt(.failed):
            unlockNotice = .message(BiometricCopy.notRecognised(kind))
        case .prompt(.lockedOut):
            biometricOffer = nil
            unlockNotice = .message(BiometricCopy.lockedOut(kind))
        case .prompt(.notEnrolled), .invalidated:
            // A face or finger was added or removed, or all were: the item no longer
            // opens. Turn the setting off.
            biometric?.turnOff(for: userId)
            biometricOffer = nil
            unlockNotice = .message(BiometricCopy.changed(kind))
            refreshBiometricSetting()
        case .prompt(.notAvailable), .prompt(.noPasscode):
            biometricOffer = nil
            unlockNotice = .message(BiometricCopy.unavailable(kind))
        case .failure:
            unlockNotice = .message(BiometricCopy.unavailable(kind))
        }
    }

    /// Turns Face ID unlock on or off, from settings, while unlocked.
    ///
    /// On: the device must have a passcode and a face or finger set up, the prompt must
    /// pass, and a fresh read's key check must verify with the held key. Only then is the
    /// key stored and the setting turned on. Any failure leaves it off and says why.
    /// Neither direction bumps the epoch, so the library, a locked note and the editor
    /// are untouched. Writes nothing to the server.
    public func setBiometricUnlock(_ on: Bool) async {
        guard
            let gateway, let biometric, screen == .unlocked,
            let user, keyHolder.userId == user.id, biometricSetting?.isWorking != true
        else { return }
        biometricSetting?.note = nil
        guard on else {
            biometric.turnOff(for: user.id)
            refreshBiometricSetting()
            return
        }

        let kind = biometric.kind
        switch biometric.availability {
        case .available:
            break
        case .noPasscode:
            return failBiometricSetting(BiometricCopy.noPasscode)
        case .notEnrolled(let kind):
            return failBiometricSetting(BiometricCopy.notEnrolled(kind))
        case .lockedOut(let kind):
            return failBiometricSetting(BiometricCopy.settingLockedOut(kind))
        case .notAvailable:
            return failBiometricSetting(BiometricCopy.notAvailable)
        }

        // After an unlock from the copy the server must confirm it first, or a stale key
        // would be stored under the new version.
        let started = epoch
        do {
            try await confirmUnlock(started)
        } catch {
            guard epoch == started, screen == .unlocked else { return }
            return failBiometricSetting(error as? AuthGatewayError == .network ? BiometricCopy.offline(kind) : BiometricCopy.failed(kind))
        }
        biometricSetting?.isWorking = true
        let prompt = await biometric.confirmUser()
        guard epoch == started, screen == .unlocked, self.user == user, keyHolder.userId == user.id else { return }
        switch prompt {
        case .success:
            break
        case .cancelled, .failed:
            return failBiometricSetting(BiometricCopy.notConfirmed(kind))
        case .lockedOut:
            return failBiometricSetting(BiometricCopy.settingLockedOut(kind))
        case .notEnrolled:
            return failBiometricSetting(BiometricCopy.notEnrolled(kind))
        case .noPasscode:
            return failBiometricSetting(BiometricCopy.noPasscode)
        case .notAvailable:
            return failBiometricSetting(BiometricCopy.notAvailable)
        }

        let account: AccountMetadata
        do {
            account = try await ExpectedUserReader(base: accountReader(gateway), userId: user.id).readAccount()
        } catch AuthGatewayError.sessionRejected {
            guard epoch == started else { return }
            showSignIn()
            return
        } catch AuthGatewayError.network {
            guard epoch == started else { return }
            return failBiometricSetting(BiometricCopy.offline(kind))
        } catch {
            guard epoch == started else { return }
            return failBiometricSetting(BiometricCopy.failed(kind))
        }
        // No await between this check and the store.
        guard epoch == started, screen == .unlocked, self.user == user, let keys = keyHolder.keys, keyHolder.userId == user.id else { return }
        switch biometric.enrol(keys, for: user.id, account: account) {
        case .stored:
            biometricSetting?.isWorking = false
            // Turned on from settings while the question was up: it has its answer.
            biometricInvite = nil
            refreshBiometricSetting()
        case .needsMigration:
            failBiometricSetting(BiometricCopy.needsMigration(kind))
        case .keyCheckFailed, .keychainFailed, .biometricSetChanged:
            failBiometricSetting(BiometricCopy.failed(kind))
        }
    }

    private func failBiometricSetting(_ note: String) {
        refreshBiometricSetting()
        biometricSetting?.isWorking = false
        biometricSetting?.note = note
    }

    /// After a passphrase unlock with the setting on: once the follow-ups have run, read
    /// fresh, verify the held key and replace the stored item, with the current
    /// `keyCheckVersion`. The web re-saves a remembered key on every unlock the same
    /// way. A migration this unlock ran is in the read, so the item gets its version.
    private func refreshBiometricKey(for userId: LowercaseUUID, epoch started: Int) {
        guard let gateway, let biometric, biometric.isOn(for: userId) else { return }
        let previous = followUpTask
        let reader = ExpectedUserReader(base: accountReader(gateway), userId: userId)
        biometricTask = Task { [weak self] in
            await previous?.value
            guard let self, self.isCurrent(started), !Task.isCancelled else { return }
            guard let account = try? await reader.readAccount() else { return }
            // No await between this check and the store.
            guard
                self.isCurrent(started), self.screen == .unlocked,
                let keys = self.keyHolder.keys, self.keyHolder.userId == userId
            else { return }
            if biometric.refresh(keys, for: userId, account: account) == .biometricSetChanged {
                self.refreshBiometricSetting()
            }
        }
    }

    /// Waits for the stored-key refresh, if any. For tests.
    func biometricWorkFinished() async {
        await biometricTask?.value
    }

    /// In the background the offer waits for the return (`didBecomeActive`).
    private func offerBiometricAfterLock() {
        if lockedInBackground { biometricOffer = nil } else { refreshBiometricOffer() }
    }

    /// Sets the unlock screen's offer for the signed-in user. A changed biometric set
    /// turns the setting off here, and says so.
    private func refreshBiometricOffer() {
        defer { refreshBiometricSetting() }
        guard let biometric, let user, screen == .locked else {
            biometricOffer = nil
            return
        }
        switch biometric.offer(for: user.id) {
        case .none:
            biometricOffer = nil
        case .offer(let kind):
            biometricOffer = kind
        case .changed(let kind):
            biometricOffer = nil
            unlockNotice = .message(BiometricCopy.changed(kind))
        }
    }

    private func refreshBiometricSetting() {
        guard let biometric else {
            biometricSetting = nil
            return
        }
        guard let user else {
            biometricSetting = BiometricSettingState(kind: biometric.kind, isOn: false)
            return
        }
        let note = biometricSetting?.note
        let isWorking = biometricSetting?.isWorking ?? false
        biometricSetting = BiometricSettingState(kind: biometric.kind, isOn: biometric.isOn(for: user.id), note: note, isWorking: isWorking)
    }

    // MARK: Library

    /// Pulls and decrypts the library for the open vault. Pull to refresh calls it again.
    ///
    /// Read-only: the puller has no write path. The result is dropped when the epoch,
    /// the screen or the user changed while it ran, so a pull that returns after a lock,
    /// a sign-out or a sign-in as someone else shows and keeps nothing.
    /// The first load, a pull to refresh, or Retry. From a list already shown or from a
    /// failed load it is a refresh: the sync runs a full sync and waits for it. Without
    /// that, Retry after a first sync that failed would read the same state again and
    /// send nothing.
    public func loadLibrary() async {
        var refresh = false
        switch library.state {
        case .loaded, .failed: refresh = true
        case .idle, .loading: break
        }
        await loadLibrary(refresh: refresh)
    }

    private func loadLibrary(refresh: Bool) async {
        guard screen == .unlocked, let keys = keyHolder.keys, let userId = keyHolder.userId else { return }
        if let sync, sync.isOpen(for: userId) {
            await loadLocalLibrary(sync, keys: keys, userId: userId, refresh: refresh)
            return
        }
        guard let puller else { return }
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
        case .background:
            if let left = didEnterBackground() { autoLockWake?.schedule(after: left) }
            sync?.appEnteredBackground()
        case .active:
            // Auto-lock first: a vault that locks here starts no sync.
            autoLockWake?.cancel()
            didBecomeActive()
            sync?.appBecameActive()
            if user != nil, screen == .setUp || screen == .locked {
                Task { [weak self] in _ = await self?.refreshClientVersion() }
            }
        case .inactive: break
        }
    }

    // MARK: Sync (168-5)

    /// Attaches the sync engine's owner. Call once, before `start()`.
    public func attachSync(_ sync: any SessionSync) {
        guard self.sync == nil else { return }
        self.sync = sync
        sync.onLocalChange = { [weak self] in
            guard let self, self.screen == .unlocked else { return }
            Task { await self.loadLibrary(refresh: false) }
        }
        sync.onSessionRefused = { [weak self] in
            guard let self, self.screen == .unlocked else { return }
            self.showSignIn()
        }
    }

    /// Starts sync for the open vault, if this account gets one. Only from `.unlocked`
    /// with keys held. After an unlock from the copy it starts too: the notes on this phone
    /// open and edits queue, and `RequestGate` holds every request.
    private func startSyncIfAllowed() {
        guard
            let sync, screen == .unlocked,
            let user, keyHolder.keys != nil, keyHolder.userId == user.id
        else { return }
        sync.vaultOpened(userId: user.id, keyHolder: keyHolder)
    }

    /// The library from the local store, for an account with a sync open.
    private func loadLocalLibrary(_ sync: any SessionSync, keys: MasterKey, userId: LowercaseUUID, refresh: Bool) async {
        let started = epoch
        let generation = library.beginLoad()
        let result = await sync.localLibrary(keys: keys, userId: userId, refresh: refresh)
        guard epoch == started, screen == .unlocked, keyHolder.userId == userId else { return }
        library.finishLoad(generation, with: result)
    }

    // MARK: Auto-lock

    // The key goes when the time is up, not when the app comes back. iOS suspends an app
    // seconds after it leaves the screen, and a suspended app runs nothing. So there are
    // three chances, and the last one always holds:
    // 1. `autoLockTimer`, while the app still runs.
    // 2. `autoLockWake`: iOS may wake the app after the time, when it chooses, or never.
    // 3. `didBecomeActive`: the app is back, and locks before it shows anything.
    // In every case the lock is the same one: open notes are saved with the key first.

    /// A key is held or on its way.
    private var mayAutoLock: Bool {
        screen == .unlocked || screen == .newPassphrase || screen == .setUp || (screen == .locked && isWorking)
    }

    /// How long until the auto-lock is due, zero or less when it is. Nil when the app is
    /// in front, there is nothing to lock, or the reader turned auto-lock off.
    private var timeUntilAutoLock: Duration? {
        guard let since = backgroundedAt, let limit = lockAfterThisBackground, mayAutoLock else { return nil }
        return limit - since.duration(to: now())
    }

    /// The app went to the background. Returns how long until it must lock, or nil when
    /// it never must. The caller asks iOS for a wake then.
    @discardableResult
    public func didEnterBackground() -> Duration? {
        // Locked and put away: Face ID starts by itself when the app is back in front.
        if screen == .locked { biometricAutoPromptDue = true }
        if backgroundedAt == nil {
            backgroundedAt = now()
            if let autoLockSetting {
                lockAfterThisBackground = autoLockSetting(user?.id)
            } else {
                lockAfterThisBackground = autoLockAfter
            }
        }
        autoLockTimer?.cancel()
        autoLockTimer = nil
        guard let left = timeUntilAutoLock else { return nil }
        let wait = waitForAutoLock
        autoLockTimer = Task { [weak self] in
            try? await wait(max(left, .zero))
            guard !Task.isCancelled else { return }
            self?.lockWhenDue()
        }
        return max(left, .zero)
    }

    /// Locks when the app has been in the background for the auto-lock time. Does nothing
    /// in front, or before the time. Returns how long is left, or nil when nothing waits.
    @discardableResult
    public func lockWhenDue() -> Duration? {
        guard let left = timeUntilAutoLock else { return nil }
        guard left <= .zero else { return left }
        lockedInBackground = true
        autoLock()
        return nil
    }

    /// iOS woke the app for the auto-lock. Too early: ask again for the time left.
    public func wokeForAutoLock() {
        if let left = lockWhenDue() { autoLockWake?.schedule(after: left) }
    }

    /// The app is in front again. Locks when it was away for the auto-lock time or longer.
    public func didBecomeActive() {
        autoLockTimer?.cancel()
        autoLockTimer = nil
        let isDue = timeUntilAutoLock.map { $0 <= .zero } ?? false
        backgroundedAt = nil
        if isDue { autoLock() }
        readSignInAgain()
        confirmUnlockIfNeeded()
        guard lockedInBackground else { return }
        lockedInBackground = false
        // Asked only now: a phone that is itself locked may not say what Face ID can do.
        guard screen == .locked, !isWorking else { return }
        biometricAutoPromptDue = true
        refreshBiometricOffer()
    }

    private func autoLock() {
        if screen == .setUp { autoLockSetup() } else { lock(reason: .autoLock) }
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

    // MARK: Account setup (169-5)

    /// The steps of new account setup, as on the web (`PassphraseSetup.tsx`). Two for the
    /// reader: a passphrase, then a check that they kept what opens their notes.
    public enum SetupStep: Equatable, Sendable {
        /// Step 1: choose a passphrase.
        case passphrase
        /// Step 2 for a suggested passphrase: two of its words typed back. Then the one write.
        case checkWords
        /// Step 2 for the reader's own: the recovery key, shown once.
        case recoveryKey
        /// Step 2 for the reader's own: the recovery key typed back. Then the one write.
        case confirmRecoveryKey
    }

    /// Step 1 to step 2 with the reader's own passphrase: checks it, then makes `K`, the
    /// wraps and the recovery key in memory (`AccountSetup.prepare`). Writes nothing. The
    /// caller has already taken the text out of the fields and cleared them.
    public func prepareSetup(passphrase: String, confirmation: String) async {
        guard screen == .setUp, setupStep == .passphrase, user != nil, !isWorking else { return }
        setupError = nil
        if clientVersionGate.blocksSends { return }
        if let violation = PassphrasePolicy.validate(passphrase) {
            setupError = violation.message
            return
        }
        // The web compares with `!==`: code unit for code unit.
        guard passphrase.utf16.elementsEqual(confirmation.utf16) else {
            setupError = SetupCopy.mismatch
            return
        }
        await prepareSetup(passphrase, suggested: false)
    }

    private func prepareSetup(_ passphrase: String, suggested: Bool) async {
        guard let user else { return }
        // A new epoch: anything still running for this screen is dropped.
        epoch += 1
        let started = epoch
        isWorking = true
        let versionStatus = await refreshClientVersion()
        guard epoch == started, screen == .setUp, self.user == user else { return }
        if ClientVersionGuard.blocksSends(versionStatus) || clientVersionGate.blocksSends {
            isWorking = false
            if suggested { setupSuggestion = passphrase }
            return
        }
        let userId = user.id
        // Argon2id runs inside; keep it off the main actor.
        let result: Result<AccountSetup, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try AccountSetup.prepare(passphrase: passphrase, userId: userId, suggested: suggested))
            } catch {
                return .failure(error)
            }
        }.value
        guard epoch == started, screen == .setUp, self.user == user else {
            if case .success(let setup) = result { await setup.discard() }
            return
        }
        switch result {
        case .success(let setup):
            accountSetup = setup
            if suggested {
                setupWordCheck = SetupWordCheck(passphrase: passphrase)
                setupStep = .checkWords
                isWorking = false
                return
            }
            // Still busy while the key is read: step 1 is not open to a new suggestion or
            // a second Continue until step 2 shows.
            let text = await setup.recoveryKeyText
            // Put away while the key was read. The epoch bump that did it cleared
            // `isWorking` (`lock`, `autoLockSetup`, sign-out).
            guard epoch == started, accountSetup === setup else { return }
            setupRecoveryKey = text
            setupStep = .recoveryKey
            isWorking = false
        case .failure(let error):
            isWorking = false
            setupError = (error as? PassphrasePolicy.Violation)?.message ?? SetupCopy.failed
            // The reader may have saved these words already: keep them on screen.
            if suggested { setupSuggestion = passphrase }
        }
    }

    /// "I've saved it": on to typing the key back.
    public func recoveryKeySaved() {
        guard screen == .setUp, setupStep == .recoveryKey, !isWorking else { return }
        setupError = nil
        setupStep = .confirmRecoveryKey
    }

    /// "Show the key again".
    public func showRecoveryKeyAgain() {
        guard screen == .setUp, setupStep == .confirmRecoveryKey, !isWorking else { return }
        setupError = nil
        setupStep = .recoveryKey
    }

    /// "Back" from step 2. A recovery key shown so far is put away, and Continue makes a new
    /// one. A suggested passphrase stays the same ("Show the words again"). Closed once a
    /// write went out: the server may hold that setup.
    public func backToPassphrase() {
        guard screen == .setUp, setupStep != .passphrase, !isWorking, !setupWriteSent else { return }
        let words = setupWordCheck?.passphrase
        epoch += 1
        setupSuggestion = words
    }

    /// "Open my notes": checks the two typed words, then sets the account up with no recovery
    /// key. Wrong words write nothing.
    public func saveSetup(typedWords: [String]) async {
        guard screen == .setUp, setupStep == .checkWords, let check = setupWordCheck, !isWorking else { return }
        setupError = nil
        guard check.matches(typedWords) else {
            setupError = SetupCopy.wrongWords
            return
        }
        await saveSetup()
    }

    /// "Save recovery key": checks the typed key, then sets the account up with it.
    public func saveSetup(typedRecoveryKey: String) async {
        guard screen == .setUp, setupStep == .confirmRecoveryKey, let shown = setupRecoveryKey, !isWorking else { return }
        setupError = nil
        guard RecoveryKey.textsMatch(typedRecoveryKey, shown) else {
            setupError = SetupCopy.keyNotMatchingYet
            return
        }
        await saveSetup()
    }

    /// The one write (`AccountSetup.commit`), through the setup store, once step 2 is passed.
    /// Keys come back only after the read-back shows this setup stored, and the library
    /// opens. On failure the setup stays, so a retry writes the same wraps or recognises that
    /// the last write landed.
    ///
    /// If another device finished setup first, nothing is written and the screen goes to
    /// unlock.
    private func saveSetup() async {
        guard let gateway, let user, let setup = accountSetup else { return }
        let started = epoch
        isWorking = true
        let versionStatus = await refreshClientVersion()
        guard epoch == started, screen == .setUp, self.user == user, accountSetup === setup else { return }
        if ClientVersionGuard.blocksSends(versionStatus) || clientVersionGate.blocksSends {
            isWorking = false
            return
        }
        let gate = clientVersionGate
        let mayWrite: @Sendable () async -> Bool = { [weak self] in
            guard !gate.blocksSends else { return false }
            return await self?.setupWriteGoesOut(started) ?? false
        }
        guard let base = accountSetupStore(gateway, for: user.id, mayWrite: mayWrite) else {
            isWorking = false
            setupError = SetupCopy.failed
            return
        }
        let store = WriteTrackingStore(base: base)
        let result: Result<MasterKey, any Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try await setup.commit(store: store))
            } catch {
                return .failure(error)
            }
        }.value
        let writeSent = await store.writeAttempted
        // Also when a lock put this setup away meanwhile.
        if await setup.isStored { markMetadataMoved(for: user.id) }
        guard epoch == started, screen == .setUp, self.user == user, accountSetup === setup else {
            // Locked, signed out or switched meanwhile. The keys go nowhere.
            if case .success(let keys) = result { keys.wipe() }
            return
        }
        isWorking = false
        if writeSent { setupWriteSent = true }

        switch result {
        case .success(let keys):
            // Confirmed by the read-back. No await between the checks above and `hold`.
            openSetUpNotes(keys, for: user)
        case .failure(VaultProcedureError.alreadySetUp), .failure(AuthGatewayError.keyNotInTable):
            // Another device finished first, or an app from before the table did. Nothing
            // here was written over it: unlock with that passphrase.
            epoch += 1
            unlockNotice = .message(SetupCopy.setUpElsewhere)
            unlockMethod = .passphrase
            screen = .locked
            refreshBiometricOffer()
        case .failure(AuthGatewayError.sessionRejected):
            showSignIn()
        case .failure(let error):
            setupError = SetupCopy.text(for: error, writeSent: setupWriteSent)
        }
    }

    /// Asked right before the write is sent. Noted here and not when the save returns, so an
    /// auto-lock while it is on its way knows that the server may hold this setup.
    private func setupWriteGoesOut(_ started: Int) -> Bool {
        guard isCurrent(started) else { return false }
        setupWriteSent = true
        return true
    }

    /// The confirmed keys go to `keyHolder`, and the library opens.
    private func openSetUpNotes(_ keys: MasterKey, for user: SignedInUser) {
        // Nothing on screen or in memory keeps the words, the key or the setup from here on.
        dropSetupWork()
        lockouts[user.id] = nil
        keyHolder.hold(keys, for: user.id)
        unlockMethod = .passphrase
        screen = .unlocked
        // The setup's keys are an unlock too (168-5). Never while `.setUp`.
        startSyncIfAllowed()
        // The web writes its starter notes at this point of setup, before the library
        // first loads. Only into an open sync: the test account, while the editing
        // switch is off. Every other account gets none.
        if let sync, sync.isOpen(for: user.id), keyHolder.userId == user.id, let held = keyHolder.keys {
            sync.seedStarterNotes(userId: user.id, keys: held)
        }
        inviteBiometric(for: user.id)
    }

    // MARK: Suggested passphrase

    /// Step 1 shows a suggestion: draws one if there is none.
    public func showSetupSuggestion() {
        guard screen == .setUp, setupStep == .passphrase, !isWorking, setupSuggestion == nil else { return }
        setupSuggestion = makeSuggestion()
    }

    /// "Another one". A fresh draw, as on the web, which does not compare it with the
    /// last one: with 65 bits a repeat does not happen.
    public func anotherSetupSuggestion() {
        guard screen == .setUp, setupStep == .passphrase, !isWorking else { return }
        setupSuggestion = makeSuggestion()
    }

    /// The reader left step 1 without using it, or chose to type their own.
    public func clearSetupSuggestion() {
        setupSuggestion = nil
    }

    /// Continue with the suggestion: `AccountSetup` checks that it is one. Step 2 holds it
    /// (`setupWordCheck`), and a failure puts it back on step 1.
    public func prepareSetupWithSuggestion() async {
        guard screen == .setUp, setupStep == .passphrase, user != nil, !isWorking, let suggestion = setupSuggestion else { return }
        setupError = nil
        if clientVersionGate.blocksSends { return }
        setupSuggestion = nil
        await prepareSetup(suggestion, suggested: true)
    }

    /// Part of every epoch bump: the Settings deletion flow closes, and its late results
    /// go nowhere. Welcome back and its status are kept (`AccountDeletionModel`).
    private func dropDeletionFlow() {
        deletion.vaultLocked()
    }

    /// Auto-lock on the setup screen: setup starts again at step 1 and nothing is kept. Not
    /// once a write went out: the account may be set up with the words the reader saved, and
    /// step 1 would offer them others. The unlock screen asks the server which it is.
    private func autoLockSetup() {
        let mayBeSetUp = setupWriteSent
        epoch += 1
        defer {
            if mayBeSetUp, let user {
                unlockNotice = nil
                unlockMethod = .passphrase
                screen = .locked
                refreshBiometricOffer()
                Task { await checkSetUp(for: user) }
            }
        }
        // A prepare or save still running fails its epoch check and returns without
        // touching this, as on `lock(reason:)`: clear it here, or step 1 stays disabled.
        isWorking = false
    }

    /// Part of every epoch bump: the setup in memory, the words and the key on screen go.
    private func dropSetupWork() {
        if let setup = accountSetup {
            accountSetup = nil
            Task { await setup.discard() }
        }
        setupWordCheck = nil
        setupRecoveryKey = nil
        setupError = nil
        setupWriteSent = false
        setupStep = .passphrase
        setupSuggestion = nil
    }

    // MARK: Private

    private func enterLocked(_ signedIn: SignedInUser) async {
        if signInUnread {
            // A sign-in starts with nothing stored, as after a sign-out.
            signInUnread = false
            biometric?.deleteAll()
            keyRecords?.forget()
        }
        keyHolder.clear()
        library.clear()
        user = signedIn
        unlockNotice = nil
        signInError = nil
        unlockMethod = .passphrase
        setRecoveryKeyState(.unknown)
        screen = .locked
        biometricAutoPromptDue = true
        refreshBiometricOffer()
        await checkSetUp(for: signedIn)
    }

    /// One fresh read on reaching the unlock screen: an account with no passphrase sees
    /// setup before it types anything, and a session the server refuses goes back to
    /// sign-in.
    private func checkSetUp(for signedIn: SignedInUser) async {
        guard let gateway else { return }
        let started = epoch
        do {
            let account = try await accountReader(gateway).readAccount()
            guard epoch == started, screen == .locked, user == signedIn, account.userId == signedIn.id else { return }
            if account.metadata["encryption_salt"]?.isTruthy != true {
                _ = await refreshClientVersion()
                guard epoch == started, screen == .locked, user == signedIn else { return }
                screen = .setUp
            }
        } catch AuthGatewayError.sessionRejected {
            guard epoch == started else { return }
            showSignIn()
        } catch {
            // Offline or a server error: stay on the unlock screen. Unlocking reads again
            // and says what went wrong.
        }
    }

    /// `started`: `recoveryKeyReads` when the reader was made.
    private func noteRecoveryKey(in account: AccountMetadata, readSince started: Int) {
        guard let user, account.userId == user.id, recoveryKeyReads == started else { return }
        recoveryKeyState = RecoveryKeyState(account)
        // The web's test: `vault.recoveryWrap != null`.
        if let wrap = account.metadata["vault"]?.objectValue?["recoveryWrap"], wrap != .null { hasRecoveryKey = true }
    }

    /// The app knows without a read: it has just written the key, or a setup without one.
    private func setRecoveryKeyState(_ state: RecoveryKeyState) {
        recoveryKeyReads += 1
        recoveryKeyState = state
        hasRecoveryKey = state == .present
    }

    private func handleUnlockFailure(_ error: any Error) async {
        switch error {
        case PassphraseUnlock.Failure.notSetUp:
            // Shows setup, unless the account cannot be read a second time.
            if let user { await checkSetUp(for: user) }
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
        case AuthGatewayError.keyNotInTable:
            unlockNotice = .message(UnlockCopy.keyNotInTable)
        case is KeyMemoryError:
            // A key was wiped under the procedure: nothing opened, so ask again.
            unlockNotice = .message(UnlockCopy.generic)
        default:
            unlockNotice = .message(UnlockCopy.generic)
        }
    }

    private func recordFailedAttempt(for userId: LowercaseUUID, isOffline: Bool) {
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
            unlockNotice = .message(UnlockCopy.wrongPassphrase(attemptsRemaining: UnlockCopy.maxFailedAttempts - lockout.failedAttempts, isOffline: isOffline))
        }
    }

    /// The server refused the session somewhere outside `AppSession` (the deletion
    /// flow). Back to sign-in like every other refusal: keys and screen cleared, sync
    /// stopped, and the local database kept, since it may hold words not yet sent. Only
    /// the reader's own sign-out deletes it (168-5).
    public func sessionWasRefused() {
        guard screen != .notConfigured, screen != .signIn else { return }
        showSignIn()
    }

    /// Back to sign-in with nothing of the last user left on screen or in memory.
    ///
    /// `clearingLocalData`: the explicit sign-out only. It deletes the local database,
    /// as the web's `signOut` deletes IndexedDB (sync state, then the offline database).
    /// A session the server refused keeps it: that is not the reader's choice, and the
    /// queue may hold words not yet sent. The web clears only in-memory sync state then.
    private func showSignIn(clearingLocalData: Bool = false) {
        epoch += 1
        // No stored key outlives it, for any user. The epoch bump above already stopped
        // sync and closed the database.
        biometric?.deleteAll()
        keyRecords?.forget()
        if clearingLocalData { sync?.clearLocalData() }
        biometricOffer = nil
        keyHolder.clear()
        library.clear()
        user = nil
        signInError = nil
        unlockNotice = nil
        newPassphraseError = nil
        unlockMethod = .passphrase
        setRecoveryKeyState(.unknown)
        isWorking = false
        backgroundedAt = nil
        lockedInBackground = false
        screen = .signIn
        refreshBiometricSetting()
    }
}

/// Asks the system to run the app once the auto-lock time has passed (the app's
/// `BGTaskScheduler`). A wake is a request: iOS picks the moment, and may never grant it.
@MainActor
public protocol AutoLockWake: AnyObject {
    /// Replaces an earlier request.
    func schedule(after delay: Duration)
    func cancel()
}

/// The settings row for Face ID unlock.
public struct BiometricSettingState: Equatable, Sendable {
    /// What to call it: Face ID, Touch ID or Optic ID.
    public var kind: BiometricKind
    public var isOn: Bool
    /// Why turning it on failed. Cleared on the next try.
    public var note: String?
    public var isWorking: Bool

    public init(kind: BiometricKind, isOn: Bool, note: String? = nil, isWorking: Bool = false) {
        self.kind = kind
        self.isOn = isOn
        self.note = note
        self.isWorking = isWorking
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

/// Remembers whether a write was attempted through it, so the session can tell "nothing
/// changed" from "may have changed" when a later read fails.
actor WriteTrackingStore: AccountMetadataStore {
    let base: any AccountMetadataStore
    private(set) var writeAttempted = false

    init(base: any AccountMetadataStore) {
        self.base = base
    }

    func readAccount() async throws -> AccountMetadata {
        try await base.readAccount()
    }

    func writeMetadata(_ patch: [String: JSONValue]) async throws {
        writeAttempted = true
        try await base.writeMetadata(patch)
    }
}

/// Tells the session about every account the server returned.
private struct NotingStore: AccountMetadataStore {
    let base: any AccountMetadataStore
    let note: @Sendable (AccountMetadata) async -> Void

    func readAccount() async throws -> AccountMetadata {
        let account = try await base.readAccount()
        await note(account)
        return account
    }

    func writeMetadata(_ patch: [String: JSONValue]) async throws { try await base.writeMetadata(patch) }
}

private struct NotingReader: AccountMetadataReader {
    let base: any AccountMetadataReader
    let note: @Sendable (AccountMetadata) async -> Void

    func readAccount() async throws -> AccountMetadata {
        let account = try await base.readAccount()
        await note(account)
        return account
    }
}
