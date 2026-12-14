import Foundation

/// Sign-in error text, from `sanitizeErrorMessage` in `src/components/Auth.tsx`.
///
/// The web matches on the server's message so it never shows technical detail or tells
/// whether an email has an account. One difference: the web passes an unrecognised
/// message through as is. Here anything unrecognised is the generic line, because a
/// message from the Swift client or the OS is not one the web has ever vetted.
public enum SignInErrorText {
    public static let invalidCredentials = "Invalid email or password"
    public static let emailNotConfirmed = "Please confirm your email before signing in"
    public static let rateLimited = "Too many attempts. Please try again later"
    public static let network = "Network error. Please check your connection"
    public static let generic = "An error occurred. Please try again"

    public static func text(for error: Error) -> String {
        guard let error = error as? AuthGatewayError else { return generic }
        switch error {
        case .network:
            return network
        case .sessionRejected:
            return generic
        case .server(let message):
            return text(forServerMessage: message)
        }
    }

    /// The web's rules, in the web's order, for the cases sign-in can reach.
    static func text(forServerMessage message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("invalid login credentials") || lower.contains("invalid email or password") {
            return invalidCredentials
        }
        if lower.contains("email not confirmed") {
            return emailNotConfirmed
        }
        if lower.contains("rate limit") || lower.contains("too many requests") {
            return rateLimited
        }
        if lower.contains("network") || lower.contains("fetch") {
            return network
        }
        return generic
    }
}

/// The unlock screen's words, from `src/components/PassphraseUnlock.tsx` and
/// `src/services/vaultUnlock.ts`. The web offers a recovery key and "Remember this
/// browser" here; milestone 166 offers neither, so their lines are left out.
public enum UnlockCopy {
    public static let title = "Unlock your notes"
    public static let body = "Enter your passphrase to decrypt and access your notes."
    public static let fieldLabel = "Passphrase"
    public static let placeholder = "Enter your passphrase"
    public static let button = "Unlock"
    public static let buttonBusy = "Unlocking..."
    public static let emptyPassphrase = "Please enter your passphrase"

    /// Five wrong passphrases in a row lock the form for a minute, as on the web.
    public static let maxFailedAttempts = 5
    public static let lockoutSeconds = 60

    public static func wrongPassphrase(attemptsRemaining: Int) -> String {
        "Incorrect passphrase. \(attemptsRemaining) \(attemptsRemaining == 1 ? "attempt" : "attempts") remaining before a short lockout."
    }

    public static func lockedOut(seconds: Int) -> String {
        "Too many incorrect attempts. Try again in \(seconds)s."
    }

    public static func lockedButton(seconds: Int) -> String {
        "Locked for \(seconds)s"
    }

    /// The web throws these from `unlockWithLegacyKeys` and shows them after
    /// "Unlock failed: ".
    public static let incompleteKeyCheck = "Unlock failed: Vault metadata is incomplete. Please sign out and sign back in."
    public static let unsupportedKeyCheckFormat = "Unlock failed: Vault metadata uses an unsupported format. Please sign out and sign back in."
    /// The web shows "Invalid salt length: expected 16, got N" here, or a base64 error.
    public static let invalidSalt = "Unlock failed: Invalid salt length"
    public static let network = "Unlock failed: \(SignInErrorText.network)"
    public static let generic = "Unlock failed: \(SignInErrorText.generic)"

    /// No `encryption_salt`: the account never set a passphrase. The plan names this
    /// line (milestone 166). Setup happens on the web; this app does not offer it.
    public static let notSetUpTitle = "Finish setup on the web"
    public static let notSetUpBody = "This account has no passphrase yet. Set one in Yidhan on the web, then unlock here."
}
