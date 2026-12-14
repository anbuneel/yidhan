import Foundation
import Observation

/// The deletion status, the "Letting go" flow and the "Welcome back" prompt, as on the
/// web (`LettingGoModal.tsx`, `ReAuthModal.tsx`, `WelcomeBackPrompt.tsx`).
///
/// - After a sign-in, the status is read. A pending request shows "Welcome back": Stay
///   cancels it; Continue letting go signs out.
/// - In settings, "Let go of Yidhan" reads the status again. A pending request shows it
///   and sends nothing more. Otherwise: "Letting go", then "Confirm it's you" (the
///   password, or an emailed code for Google and GitHub accounts), then the request.
/// - A request that succeeds signs out, as the web does. Nothing else is cleared here:
///   the sign-out is the app's ordinary one.
///
/// Every result is dropped when the signed-in account changed while it ran (a sign-out,
/// or a sign-in as someone else), so a late answer changes nothing for the next user.
/// The Settings flow ("Letting go", "Confirm it's you") also closes on every lock, and
/// its late results are dropped: a token minted before a lock is never sent. Welcome
/// back, Stay and the status work on the unlock screen, so a lock leaves them alone.
/// Status reads carry a sequence: an older read never replaces a newer result.
/// The password and the code are passed through once and never kept.
@MainActor
@Observable
public final class AccountDeletionModel {
    public enum Status: Equatable, Sendable {
        /// Not read yet for this account.
        case unknown
        case loading
        /// No active request.
        case none
        case pending(AccountDeletionStatus)
        /// The read failed.
        case unavailable
    }

    public enum Step: Equatable, Sendable {
        /// "Letting go": the date and the warning. `releaseDate` is now plus 14 days.
        case explain(releaseDate: Date)
        /// "Confirm it's you".
        case confirm(DeletionIdentity, codeSent: Bool)
    }

    public internal(set) var status: Status = .unknown
    /// The open step of the flow. Nil: closed.
    public internal(set) var step: Step?
    public internal(set) var isWorking = false
    /// Under the open step, or under the status.
    public internal(set) var error: String?
    /// "Welcome back", shown over the app after a sign-in finds a pending request.
    public internal(set) var welcomeBack: AccountDeletionStatus?
    /// A short line for the top of the screen: the farewell after a request, or
    /// "Welcome home" after Stay. Survives the sign-out the request causes.
    public internal(set) var banner: String?

    @ObservationIgnored private let gateway: (any AccountDeletionGateway)?
    @ObservationIgnored weak var session: AppSession?
    @ObservationIgnored private let now: @MainActor () -> Date
    /// The identity read when the flow began, kept until it closes.
    @ObservationIgnored private var identity: DeletionIdentity?
    /// Moves on every lock: the Settings flow's results check it.
    @ObservationIgnored private var flowGeneration = 0
    /// Whether a Settings-flow call (begin, send code, confirm) is running.
    @ObservationIgnored private var flowRunning = false
    /// Moves with every status read and every result that sets the status.
    @ObservationIgnored private var statusSequence = 0

    init(gateway: (any AccountDeletionGateway)?, now: @escaping @MainActor () -> Date = { Date() }) {
        self.gateway = gateway
        self.now = now
    }

    /// Whether this build can request a deletion at all.
    public var isAvailable: Bool { gateway != nil }

    // MARK: Called by AppSession

    /// The signed-in account changed. Everything for the last one goes.
    func accountChanged(signedIn: Bool) {
        status = .unknown
        step = nil
        isWorking = false
        error = nil
        welcomeBack = nil
        identity = nil
        flowRunning = false
        statusSequence += 1
        // The farewell stays on the sign-in screen until someone signs in.
        if signedIn { banner = nil }
    }

    /// The vault locked (any lock, auto-lock or sign-out). The Settings flow closes and
    /// whatever it was waiting for goes nowhere. Welcome back and the status stay.
    func vaultLocked() {
        flowGeneration += 1
        guard step != nil || flowRunning else { return }
        step = nil
        identity = nil
        error = nil
        if flowRunning {
            flowRunning = false
            isWorking = false
        }
    }

    /// Hides `text` after `delay`, unless the banner changed meanwhile or the wait was
    /// cancelled (the view went away, or showed a new banner).
    public func expireBanner(_ text: String, after delay: Duration) async {
        do {
            try await Task.sleep(for: delay)
        } catch {
            return
        }
        if banner == text { banner = nil }
    }

    /// After a sign-in or a restored session: read the status, and show "Welcome back"
    /// when a request is pending. The root view calls it once per signed-in account.
    public func checkAfterSignIn() async {
        guard let context = currentContext() else { return }
        await loadStatus(context, showWelcomeBack: true)
    }

    // MARK: Settings

    /// Reads the status again, for the settings section.
    public func refresh() async {
        guard let context = currentContext(), !isWorking else { return }
        await loadStatus(context, showWelcomeBack: false)
    }

    /// "Let go of Yidhan". Reads the status fresh first: a pending request is shown and
    /// nothing else is sent.
    public func begin() async {
        guard let gateway, let context = currentContext(), step == nil, !isWorking else { return }
        error = nil
        isWorking = true
        flowRunning = true
        let result: Result<(AccountDeletionStatus?, DeletionIdentity), any Error>
        do {
            let found = try await gateway.deletionStatus(for: context.userId)
            if let found, found.isActive {
                result = .success((found, DeletionIdentity(method: .password, email: nil)))
            } else {
                result = .success((found, try await gateway.identity(for: context.userId)))
            }
        } catch {
            result = .failure(error)
        }
        guard isCurrentFlow(context) else { return }
        isWorking = false
        flowRunning = false
        if case .success = result { statusSequence += 1 }
        switch result {
        case .success((let found, let identity)):
            if let found, found.isActive {
                status = .pending(found)
                return
            }
            status = .none
            self.identity = identity
            step = .explain(releaseDate: DeletionCopy.releaseDate(from: now()))
        case .failure(AuthGatewayError.sessionRejected):
            // Refused, not the reader's sign-out: the local database stays (168-5).
            session?.sessionWasRefused()
        case .failure(let failure):
            error = DeletionCopy.text(for: failure)
        }
    }

    /// "Let go" on the "Letting go" step: on to "Confirm it's you".
    public func continueToConfirm() {
        guard case .explain = step, let identity, !isWorking else { return }
        error = nil
        step = .confirm(identity, codeSent: false)
    }

    /// Closes the flow. Not while a call runs.
    public func close() {
        guard !isWorking else { return }
        step = nil
        error = nil
        identity = nil
    }

    /// "Send code", for an account with no password.
    public func sendCode() async {
        guard
            let gateway, let context = currentContext(), !isWorking,
            case .confirm(let identity, let codeSent) = step, case .emailCode = identity.method, !codeSent
        else { return }
        error = nil
        isWorking = true
        flowRunning = true
        let result: Result<Void, any Error>
        do {
            try await gateway.sendCode(for: context.userId)
            result = .success(())
        } catch {
            result = .failure(error)
        }
        guard isCurrentFlow(context), case .confirm(identity, false) = step else { return }
        isWorking = false
        flowRunning = false
        switch result {
        case .success:
            step = .confirm(identity, codeSent: true)
        case .failure(AuthGatewayError.sessionRejected):
            // Refused, not the reader's sign-out: the local database stays (168-5).
            session?.sessionWasRefused()
        case .failure(let failure):
            error = (failure as? AuthGatewayError) == .network ? DeletionCopy.offline : DeletionCopy.codeNotSent
        }
    }

    /// "Confirm": the password or the code goes to the server, which returns a token;
    /// the token goes to the request. Both in one tap, as on the web. A second tap while
    /// it runs does nothing. On success the app signs out.
    public func confirm(secret: String) async {
        guard let gateway, let context = currentContext(), !isWorking, case .confirm(let identity, let codeSent) = step else { return }
        error = nil
        let usesCode: Bool
        switch identity.method {
        case .password: usesCode = false
        case .emailCode: usesCode = true
        }
        // The code must have been sent first; the password is sent as typed.
        if usesCode, !codeSent { return }
        let value = usesCode ? secret.trimmingCharacters(in: .whitespacesAndNewlines) : secret
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = usesCode ? DeletionCopy.emptyCode : DeletionCopy.emptyPassword
            return
        }
        isWorking = true
        flowRunning = true

        let result: Result<AccountDeletionStatus, any Error>
        // Whether the password or the code was accepted. An emailed code is used up then.
        var verified = false
        do {
            let confirmation = usesCode
                ? try await gateway.confirm(code: value, for: context.userId)
                : try await gateway.confirm(password: value, for: context.userId)
            // Locked, signed out or switched while the check ran: the token goes nowhere.
            guard isCurrentFlow(context) else { return }
            verified = true
            guard confirmation.userId == context.userId else {
                isWorking = false
                flowRunning = false
                error = DeletionCopy.generic
                return
            }
            result = .success(try await gateway.requestDeletion(with: confirmation))
        } catch {
            result = .failure(error)
        }
        guard isCurrentFlow(context) else { return }
        isWorking = false
        flowRunning = false

        switch result {
        case .success(let request):
            statusSequence += 1
            step = nil
            self.identity = nil
            status = request.isActive ? .pending(request) : .none
            // The web signs out after a request (`LettingGoModal.tsx`).
            banner = DeletionCopy.farewell(date: DeletionCopy.date(request.releaseAt))
            await session?.signOut()
        case .failure(AuthGatewayError.sessionRejected):
            // Refused, not the reader's sign-out: the local database stays (168-5).
            session?.sessionWasRefused()
        case .failure(let failure):
            error = DeletionCopy.text(for: failure)
            // The code was used up by the check. As on the web, where the re-auth closes
            // and the next try starts at "Send code": offer a new code.
            if usesCode, verified { step = .confirm(identity, codeSent: false) }
        }
    }

    // MARK: Welcome back, and Stay

    /// "Stay": cancels the request. The account keeps working as it was.
    public func stay() async {
        guard let gateway, let context = currentContext(), !isWorking else { return }
        error = nil
        isWorking = true
        let result: Result<AccountDeletionStatus?, any Error>
        do {
            result = .success(try await gateway.cancelDeletion(for: context.userId))
        } catch {
            result = .failure(error)
        }
        guard isCurrent(context) else { return }
        isWorking = false
        switch result {
        case .success:
            statusSequence += 1
            status = .none
            welcomeBack = nil
            banner = DeletionCopy.welcomeHome
        case .failure(AuthGatewayError.sessionRejected):
            // Refused, not the reader's sign-out: the local database stays (168-5).
            session?.sessionWasRefused()
        case .failure(let failure):
            error = (failure as? AuthGatewayError) == .network ? DeletionCopy.offline : DeletionCopy.generic
        }
    }

    /// "Continue letting go": signs out, as on the web.
    public func continueLettingGo() async {
        guard !isWorking else { return }
        await session?.signOut()
    }

    /// Hides the banner.
    public func clearBanner() {
        banner = nil
    }

    // MARK: Private

    private struct Context {
        let userId: LowercaseUUID
        let generation: Int
        let flow: Int
    }

    private func currentContext() -> Context? {
        guard let session, let user = session.user else { return nil }
        return Context(userId: user.id, generation: session.accountGeneration, flow: flowGeneration)
    }

    /// The account is the same and the vault has not locked since the flow call began.
    private func isCurrentFlow(_ context: Context) -> Bool {
        isCurrent(context) && flowGeneration == context.flow
    }

    private func isCurrent(_ context: Context) -> Bool {
        guard let session else { return false }
        return session.accountGeneration == context.generation && session.user?.id == context.userId
    }

    private func loadStatus(_ context: Context, showWelcomeBack: Bool) async {
        guard let gateway else { return }
        statusSequence += 1
        let sequence = statusSequence
        status = .loading
        let result: Result<AccountDeletionStatus?, any Error>
        do {
            result = .success(try await gateway.deletionStatus(for: context.userId))
        } catch {
            result = .failure(error)
        }
        // Signed out or switched, or a newer read, a Stay or a request finished first.
        guard isCurrent(context), sequence == statusSequence else { return }
        switch result {
        case .success(let found):
            if let found, found.isActive {
                status = .pending(found)
                if showWelcomeBack { welcomeBack = found }
            } else {
                status = .none
            }
        case .failure:
            // As on the web, a failed read shows no prompt. Settings says it did not load.
            status = .unavailable
        }
    }
}
