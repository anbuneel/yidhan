import Foundation

// Account deletion (169-5): the status, the re-auth and the request and cancel, over the
// server flow the web uses (`src/services/accountDeletion.ts`).
//
// - `confirm-sensitive-action` checks a password, or sends and checks an emailed code,
//   and returns a single-use token that lasts ten minutes.
// - `request_account_deletion(confirmation_token)` consumes the token and schedules the
//   deletion 14 days out. Without a fresh token for the caller it refuses (`42501`).
// - `cancel_account_deletion()` cancels a pending request.
//
// Nothing here carries a password, a code or a token into an error or a description.

/// The account's deletion request, as `account_deletion_requests` holds it.
public struct AccountDeletionStatus: Equatable, Sendable {
    public enum State: String, Sendable {
        case pending, processing, cancelled, released, failed
    }

    /// Nil for a state this build does not know.
    public let state: State?
    /// When the worker may delete the account.
    public let releaseAt: Date
    public let cancelledAt: Date?

    public init(state: State?, releaseAt: Date, cancelledAt: Date?) {
        self.state = state
        self.releaseAt = releaseAt
        self.cancelledAt = cancelledAt
    }

    /// `isActiveAccountDeletionRequest` on the web: not cancelled, and pending, being
    /// processed, or failed and waiting for a retry.
    public var isActive: Bool {
        guard cancelledAt == nil, let state else { return false }
        return state == .pending || state == .processing || state == .failed
    }

    /// Whole days left, rounded up, never below zero (`calculateDaysUntilRelease`).
    public func daysRemaining(now: Date) -> Int {
        let seconds = releaseAt.timeIntervalSince(now)
        return max(0, Int((seconds / 86_400).rounded(.up)))
    }
}

/// How the account proves it is the reader before a deletion request.
public enum ReauthMethod: Equatable, Sendable {
    /// Email and password accounts type their password.
    case password
    /// Accounts that sign in with Google or GitHub have no password. The server emails a
    /// one-time code. The label names the provider, as the web does.
    case emailCode(providerLabel: String)
}

/// What the re-auth step shows: the method, and the address a code goes to.
public struct DeletionIdentity: Equatable, Sendable {
    public let method: ReauthMethod
    public let email: String?

    public init(method: ReauthMethod, email: String?) {
        self.method = method
        self.email = email
    }

    /// The web's rule (`ReAuthModal.tsx`): the provider is Google or GitHub, or any
    /// identity is not email. Everyone else types a password.
    public static func method(provider: String?, identityProviders: [String]) -> ReauthMethod {
        let isOAuth = provider == "google" || provider == "github" || identityProviders.contains { $0 != "email" }
        guard isOAuth else { return .password }
        switch provider {
        case "google": return .emailCode(providerLabel: "Google")
        case "github": return .emailCode(providerLabel: "GitHub")
        default: return .emailCode(providerLabel: "your sign-in provider")
        }
    }
}

/// The token `confirm-sensitive-action` returned. Only a gateway makes one, from the
/// server's answer. It names the user it was issued to, and its description never shows
/// the token.
public struct DeletionConfirmation: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let userId: LowercaseUUID
    public let token: String
    public let expiresAt: Date?

    public init(userId: LowercaseUUID, token: String, expiresAt: Date?) {
        self.userId = userId
        self.token = token
        self.expiresAt = expiresAt
    }

    public var description: String { "DeletionConfirmation(redacted)" }
    public var debugDescription: String { description }
}

/// Why a deletion step stopped. No case carries text from the server.
public enum AccountDeletionError: Error, Equatable, Sendable {
    /// The password or the code was wrong (the function answered 401).
    case verificationFailed
    /// The server did not send a code.
    case codeNotSent
    /// The server refused the request's token: missing, used, expired, or another
    /// user's (`42501`). Nothing was requested.
    case confirmationRefused
    /// The worker is deleting the account now (`55000`).
    case alreadyProcessing
    /// The signed-in account is not the one this step started for. Nothing was sent.
    case accountChanged
}

/// The deletion calls. `YidhanSupabase` implements it; tests use fakes. Every call names
/// the user it is for, and the implementation sends nothing when the signed-in session
/// is someone else's.
public protocol AccountDeletionGateway: Sendable {
    /// How this account re-authenticates, and its email.
    func identity(for userId: LowercaseUUID) async throws -> DeletionIdentity
    /// The account's request, or nil when it has none. Reads only.
    func deletionStatus(for userId: LowercaseUUID) async throws -> AccountDeletionStatus?
    /// Checks the password on the server and returns a fresh token.
    func confirm(password: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation
    /// Asks the server to email a one-time code.
    func sendCode(for userId: LowercaseUUID) async throws
    /// Checks the emailed code on the server and returns a fresh token.
    func confirm(code: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation
    /// `request_account_deletion`. Consumes the token.
    func requestDeletion(with confirmation: DeletionConfirmation) async throws -> AccountDeletionStatus
    /// `cancel_account_deletion`. Nil when there was nothing to cancel.
    func cancelDeletion(for userId: LowercaseUUID) async throws -> AccountDeletionStatus?
}

/// The web's words for deletion: `LettingGoModal.tsx`, `ReAuthModal.tsx`,
/// `WelcomeBackPrompt.tsx` and `deletionCopy.ts`. No line includes a password, a code or
/// a server message.
public enum DeletionCopy {
    /// Days between "Let go" and deletion (`request_account_deletion`).
    public static let graceDays = 14

    // Settings.
    public static let section = "Account"
    public static let readyToMoveOn = "Ready to move on?"
    public static let letGoLink = "Let go of Yidhan"
    public static let checking = "Checking\u{2026}"
    public static let statusUnavailable = "The account\u{2019}s deletion status didn\u{2019}t load. Try again."
    public static let retry = "Try again"

    // "Letting go".
    public static let title = "Letting go"
    public static func willBeDeleted(on date: String) -> String {
        "Your account and notes will be deleted on \(date)."
    }
    public static let explanation = "Until then, you can sign back in and choose \u{201C}Stay\u{201D} to cancel. After that date, your account and notes are permanently deleted."
    public static let keepsakesTitle = "Download your notes first (optional)"
    public static let keepsakesBody = "Your notes are yours to keep. Use Export in Settings before you go."
    public static let cancel = "Cancel"
    public static let letGo = "Let go"
    public static let lettingGo = "Letting go..."

    // "Confirm it's you".
    public static let reauthTitle = "Confirm it\u{2019}s you"
    public static let reauthBody = "Before you begin your departure, please confirm it\u{2019}s you."
    public static func codeBody(providerLabel: String, email: String?) -> String {
        "You signed in with \(providerLabel). We\u{2019}ll send a one-time code to \(email ?? "your account email") before beginning departure."
    }
    public static let passwordLabel = "Your password"
    public static let passwordPlaceholder = "Enter your password"
    public static let codeLabel = "Verification code"
    public static let codePlaceholder = "Enter the code from your email"
    public static let sendCode = "Send code"
    public static let confirm = "Confirm"
    public static let verifying = "Verifying..."
    public static let emptyPassword = "Please enter your password"
    public static let emptyCode = "Please enter the verification code"
    public static let wrongSecret = "That doesn\u{2019}t seem right. Try again?"
    public static let codeNotSent = "Could not send verification code"
    /// The token was refused. iOS only: the web shows its generic line here.
    public static let confirmationRefused = "That confirmation is no longer valid. Confirm it\u{2019}s you again."
    public static let alreadyProcessing = "Account deletion is already being processed."
    public static let offline = "You\u{2019}re offline. Try again once you\u{2019}re back online."
    public static let generic = "Something went wrong. Please try again."

    // After the request, on the sign-in screen.
    public static func farewell(date: String) -> String {
        "Your account will be deleted on \(date). Sign in before then to cancel."
    }

    // "Welcome back", after signing in with a request pending.
    public static let welcomeBackTitle = "Welcome back"
    public static let setToBeDeleted = "Your account is set to be deleted."
    public static func deletedIn(days: Int) -> String {
        let when = days <= 0 ? "Deleted today" : "Deleted in \(days) \(days == 1 ? "day" : "days")"
        return "\(when), unless you choose Stay."
    }
    public static let continueLettingGo = "Continue letting go"
    public static let stay = "Stay"
    public static let staying = "Staying..."
    public static let welcomeHome = "Welcome home"

    /// "10 December 2026" in an English locale: day, full month, year, as the web's
    /// `toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' })`.
    public static func date(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .long, time: .omitted, locale: locale, calendar: Calendar(identifier: .gregorian), timeZone: timeZone)
        style = style.day().month(.wide).year()
        return date.formatted(style)
    }

    /// The date a request made now would release (`formatDeletionDate`).
    public static func releaseDate(from now: Date) -> Date {
        now.addingTimeInterval(TimeInterval(graceDays * 86_400))
    }

    /// The text for a failed step. Never the error's own text.
    public static func text(for error: any Error) -> String {
        switch error {
        case AccountDeletionError.verificationFailed: wrongSecret
        case AccountDeletionError.codeNotSent: codeNotSent
        case AccountDeletionError.confirmationRefused: confirmationRefused
        case AccountDeletionError.alreadyProcessing: alreadyProcessing
        case AuthGatewayError.network: offline
        default: generic
        }
    }
}
