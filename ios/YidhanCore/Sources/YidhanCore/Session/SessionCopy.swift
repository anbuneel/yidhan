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
        case .sessionRejected, .storedSignInUnreadable:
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

/// The Google and GitHub buttons' words, from `src/components/Auth.tsx`. A failed OAuth
/// sign-in uses `SignInErrorText`; a closed sheet says nothing.
public enum OAuthCopy {
    /// On the tapped button while its sheet runs.
    public static let redirecting = "Redirecting..."
    /// Between the providers and the email form.
    public static let divider = "or continue with email"

    /// VoiceOver: the web's button shows only the name next to the mark.
    public static func accessibilityLabel(_ provider: OAuthProvider) -> String {
        "Sign in with \(provider.label)"
    }
}

/// The unlock screen's words, from `src/components/PassphraseUnlock.tsx` and
/// `src/services/vaultUnlock.ts`. The web also offers "Remember this browser" here; this
/// app does not (Face ID is item 106), so that line is left out.
public enum UnlockCopy {
    public static let title = "Unlock your notes"
    /// The body when the account holds a recovery wrap.
    public static let bodyWithRecoveryKey = "Enter your passphrase, or your recovery key if you\u{2019}ve forgotten it."
    /// The body when it holds none, or the account has not been read yet.
    public static let bodyWithoutRecoveryKey = "Enter your passphrase to decrypt and access your notes. Without a recovery key, a forgotten passphrase cannot be recovered."
    /// The body while the recovery-key form shows.
    public static let bodyForRecoveryKey = "Enter your recovery key. You\u{2019}ll choose a new passphrase next."
    public static let useRecoveryKey = "Use your recovery key"
    /// Under the Face ID button while Face ID starts by itself: shows the form.
    public static let usePassphrase = "Use your passphrase"
    public static let fieldLabel = "Passphrase"
    public static let placeholder = "Enter your passphrase"
    public static let button = "Unlock"
    public static let buttonBusy = "Unlocking..."
    public static let emptyPassphrase = "Please enter your passphrase"

    /// Five wrong passphrases in a row lock the form for a minute, as on the web.
    public static let maxFailedAttempts = 5
    public static let lockoutSeconds = 60

    /// `isOffline`: checked against the copy on this phone, which does not know a passphrase
    /// that was changed elsewhere since.
    public static func wrongPassphrase(attemptsRemaining: Int, isOffline: Bool = false) -> String {
        let text = "Incorrect passphrase. \(attemptsRemaining) \(attemptsRemaining == 1 ? "attempt" : "attempts") remaining before a short lockout."
        return isOffline ? "\(text) You\u{2019}re offline: a passphrase changed on another device works here once you\u{2019}re back online." : text
    }

    /// The notes were opened without a connection, and the server has just said this.
    public static let changedElsewhere = "Your passphrase was changed on another device. Unlock with the new one."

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

/// The recovery-key form and the new-passphrase screen, from
/// `src/components/RecoveryKeyUnlockForm.tsx` and `RecoveryPassphraseReset.tsx`.
///
/// No line here ever includes the recovery key, the passphrase or a server message.
public enum RecoveryCopy {
    // The recovery-key form, on the unlock screen.
    public static let fieldLabel = "Recovery key"
    public static let placeholder = "XXXX-XXXX-XXXX-\u{2026}"
    public static let button = "Continue"
    public static let buttonBusy = "Opening\u{2026}"
    public static let usePassphrase = "Use your passphrase instead"

    public static let invalidKey = "That doesn\u{2019}t look like a recovery key. It has 52 letters and digits, in groups of four."
    public static let wrongKey = "That recovery key doesn\u{2019}t open these notes. Check it and try again."
    public static let noRecoveryKey = "This account doesn\u{2019}t have a recovery key yet."
    /// Anything else. The web never echoes the error.
    public static let unlockFailed = "Unlocking didn\u{2019}t work just now. Try again."

    // The new-passphrase screen.
    public static let resetTitle = "Choose a new passphrase"
    public static let resetBody = "Your recovery key opened your notes. Choose a new passphrase to finish. Your old passphrase stops working, and your recovery key keeps working. Devices already open keep working; the next time one asks for your passphrase, enter the new one."
    public static let newPassphraseLabel = "New passphrase"
    public static let newPassphrasePlaceholder = "At least \(PassphrasePolicy.minimumUTF16Count) characters"
    public static let confirmLabel = "Confirm new passphrase"
    public static let saveButton = "Save passphrase"
    public static let saveButtonBusy = "Saving\u{2026}"
    public static let cancel = "Cancel"

    public static let mismatch = "The two passphrases don\u{2019}t match."
    public static let offline = "You\u{2019}re offline. Setting a new passphrase needs a connection. Nothing has changed yet."
    public static let changedElsewhere = "Your passphrase was changed on another device. Choose Cancel, then unlock with it or use your recovery key again."
    public static let mayNotHaveSaved = "The new passphrase may not have saved. Try again. Your recovery key still works either way."
}

/// New account setup on the phone (169-5), from `src/components/PassphraseSetup.tsx` and
/// `RecoveryKeyKit.tsx`. The web's three steps: a passphrase, the recovery key (shown,
/// then typed back), then "Your notes are ready".
///
/// No line here ever includes the passphrase, the recovery key or a server message.
public enum SetupCopy {
    public static func stepLabel(_ step: Int) -> String { "Step \(step) of 3" }

    // Step 1.
    public static let passphraseTitle = "Choose a passphrase"
    public static let passphraseBody = "Your account signs you in. Your passphrase unlocks your notes: it encrypts them on this device, and Yidhan never sees it. Next, you\u{2019}ll get a recovery key in case you ever forget it."
    public static let passphraseLabel = "Passphrase"
    public static let passphrasePlaceholder = "At least \(PassphrasePolicy.minimumUTF16Count) characters"
    public static let confirmLabel = "Confirm passphrase"
    public static let confirmPlaceholder = "Type it again"
    public static let notMatchingYet = "These don\u{2019}t match yet."
    public static let tagsNotice = "Tag names are not encrypted; only note titles and content are."
    public static let continueButton = "Continue"
    public static let preparing = "Preparing\u{2026}"
    public static let mismatch = "The two passphrases don\u{2019}t match."
    public static func strength(_ label: String) -> String { "Strength: \(label)" }

    // Step 1, the suggested passphrase (the web's "A passphrase made for you").
    public static let suggestionLabel = "A passphrase made for you"
    public static let suggestionNote = "Picked at random on this device: \(PassphraseSuggestion.wordCount) words, very hard to guess. Keep it in a password manager or write it down."
    public static let anotherSuggestion = "Another one"
    public static let typeOwn = "Type my own instead"
    public static let useSuggestion = "Use a passphrase made for me"

    // Step 2, shown.
    public static let keyTitle = "Your recovery key"
    public static let keyBody = "Write it down, or keep it in a password manager. Yidhan can\u{2019}t show it again. With it, you can open your notes if you forget your passphrase."
    public static let copy = "Copy"
    public static let copied = "Copied"
    public static let share = "Share"
    public static let saved = "I\u{2019}ve saved it"
    public static let back = "Back"

    // Step 2, typed back.
    public static let confirmKeyTitle = "Confirm your recovery key"
    public static let confirmKeyBody = "Enter the key you saved. This checks that you have it before it starts working."
    public static let keyLabel = "Recovery key"
    public static let keyNotMatchingYet = "This doesn\u{2019}t match yet."
    public static let saveKey = "Save recovery key"
    public static let savingKey = "Saving\u{2026}"
    public static let showAgain = "Show the key again"

    // Step 3. The web always adds "A few starter notes are waiting." The phone writes
    // them only for an account whose notes it writes (the editing switch), so the
    // sentence is there only then.
    public static let doneTitle = "Your notes are ready"
    public static let doneBody = "Your passphrase opens your notes on any device. If you forget it, use your recovery key to choose a new one."
    public static let starterNotesWaiting = "A few starter notes are waiting."
    public static func doneBody(withStarterNotes: Bool) -> String {
        withStarterNotes ? doneBody + " " + starterNotesWaiting : doneBody
    }
    public static let open = "Open my notes"

    /// What the share sheet and the kit carry, like the web's printed sheet.
    public static func kitText(recoveryKey: String) -> String {
        """
        Yidhan recovery key

        \(recoveryKey)

        If you forget your passphrase, choose \u{201C}Use your recovery key\u{201D} on the unlock screen and enter this key. Keep it somewhere safe. Anyone with it can open your notes.
        """
    }

    // Failures (`setupErrorMessage` in `PassphraseSetup.tsx`).
    public static let offline = "You\u{2019}re offline. Finishing setup needs a connection. Try again once you\u{2019}re back online."
    /// Another device finished setup first. The web says to reload; the phone goes to
    /// the unlock screen and says this there.
    public static let setUpElsewhere = "This account was set up on another device. Unlock it with that passphrase."
    public static let failed = "Setup didn\u{2019}t finish. Try again."
    /// The write went out and was not confirmed. iOS only: the web shows `failed`.
    public static let changedWhileSaving = "Your account changed while this was saving. Nothing was saved. Try again."
    public static let notSavedYet = "Your setup is not saved yet. Try again. Your recovery key stays the same."

    /// The text for a failed save. Never the error's own text.
    static func text(for error: any Error, writeSent: Bool) -> String {
        switch error {
        case AuthGatewayError.network:
            return writeSent ? notSavedYet : offline
        case VaultProcedureError.notPersisted:
            return notSavedYet
        default:
            return writeSent ? notSavedYet : failed
        }
    }
}
