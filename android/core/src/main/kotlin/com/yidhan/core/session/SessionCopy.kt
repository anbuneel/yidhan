package com.yidhan.core.session

import com.yidhan.core.vault.PassphrasePolicy

/**
 * Sign-in error text, from `sanitizeErrorMessage` in `src/components/Auth.tsx`.
 *
 * It never shows technical detail or tells whether an email has an account. As on the iPhone,
 * and unlike the web, a message it does not know becomes the generic line.
 */
object SignInErrorText {
    const val INVALID_CREDENTIALS = "Invalid email or password"
    const val EMAIL_NOT_CONFIRMED = "Please confirm your email before signing in"
    const val RATE_LIMITED = "Too many attempts. Please try again later"
    const val NETWORK = "Network error. Please check your connection"
    const val GENERIC = "An error occurred. Please try again"

    fun of(error: Exception): String = when ((error as? AuthGatewayException)?.reason) {
        AuthGatewayException.Reason.NETWORK -> NETWORK
        AuthGatewayException.Reason.SERVER -> ofServerMessage(error.serverMessage)
        AuthGatewayException.Reason.SESSION_REJECTED, null -> GENERIC
    }

    /** The web's rules, in the web's order, for the cases sign-in can reach. */
    private fun ofServerMessage(message: String): String {
        fun says(vararg parts: String) = parts.any { message.contains(it, ignoreCase = true) }
        return when {
            says("invalid login credentials", "invalid email or password") -> INVALID_CREDENTIALS
            says("email not confirmed") -> EMAIL_NOT_CONFIRMED
            says("rate limit", "too many requests") -> RATE_LIMITED
            says("network", "fetch") -> NETWORK
            else -> GENERIC
        }
    }
}

/** The sign-in screen's words, from `src/components/Auth.tsx`. */
object SignInCopy {
    const val TITLE = "Welcome back"
    const val EMAIL = "Email"
    const val PASSWORD = "Password"
    const val BUTTON = "Sign in"
    const val BUTTON_BUSY = "Signing in..."
    const val SIGN_OUT = "Sign out"
}

/**
 * The unlock screen's words, from `src/components/PassphraseUnlock.tsx` and
 * `src/services/vaultUnlock.ts`.
 */
object UnlockCopy {
    const val TITLE = "Unlock your notes"
    const val BODY_WITH_RECOVERY_KEY = "Enter your passphrase, or your recovery key if you’ve forgotten it."

    /** The account holds no recovery key, or has not been read yet. */
    const val BODY = "Enter your passphrase to decrypt and access your notes. Without a recovery key, a forgotten passphrase cannot be recovered."
    const val FIELD_LABEL = "Passphrase"
    const val PLACEHOLDER = "Enter your passphrase"
    const val BUTTON = "Unlock"
    const val BUTTON_BUSY = "Unlocking..."
    const val USE_RECOVERY_KEY = "Use your recovery key"
    const val EMPTY_PASSPHRASE = "Please enter your passphrase"

    /** Five wrong passphrases in a row lock the form for a minute, as on the web. */
    const val MAX_FAILED_ATTEMPTS = 5
    const val LOCKOUT_SECONDS = 60

    fun wrongPassphrase(attemptsRemaining: Int): String {
        val attempts = if (attemptsRemaining == 1) "attempt" else "attempts"
        return "Incorrect passphrase. $attemptsRemaining $attempts remaining before a short lockout."
    }

    fun lockedOut(seconds: Int) = "Too many incorrect attempts. Try again in ${seconds}s."

    fun lockedButton(seconds: Int) = "Locked for ${seconds}s"

    const val INCOMPLETE_KEY_CHECK = "Unlock failed: Vault metadata is incomplete. Please sign out and sign back in."
    const val UNSUPPORTED_KEY_CHECK_FORMAT = "Unlock failed: Vault metadata uses an unsupported format. Please sign out and sign back in."
    const val INVALID_SALT = "Unlock failed: Invalid salt length"
    const val NETWORK = "Unlock failed: ${SignInErrorText.NETWORK}"
    const val GENERIC = "Unlock failed: ${SignInErrorText.GENERIC}"

    /** No `encryption_salt`: the account never set a passphrase. Setup here comes with K6-4. */
    const val NOT_SET_UP_TITLE = "Finish setup on the web"
    const val NOT_SET_UP_BODY = "This account has no passphrase yet. Set one in Yidhan on the web, then unlock here."
}

/**
 * The recovery-key form and the new-passphrase screen, from
 * `src/components/RecoveryKeyUnlockForm.tsx` and `RecoveryPassphraseReset.tsx`. No line here
 * ever holds the recovery key, the passphrase or a server message.
 */
object RecoveryCopy {
    const val BODY = "Enter your recovery key. You’ll choose a new passphrase next."
    const val FIELD_LABEL = "Recovery key"
    const val PLACEHOLDER = "XXXX-XXXX-XXXX-…"
    const val BUTTON = "Continue"
    const val BUTTON_BUSY = "Opening…"
    const val USE_PASSPHRASE = "Use your passphrase instead"

    const val INVALID_KEY = "That doesn’t look like a recovery key. It has 52 letters and digits, in groups of four."
    const val WRONG_KEY = "That recovery key doesn’t open these notes. Check it and try again."
    const val NO_RECOVERY_KEY = "This account doesn’t have a recovery key yet."

    /** Anything else. */
    const val UNLOCK_FAILED = "Unlocking didn’t work just now. Try again."

    const val RESET_TITLE = "Choose a new passphrase"
    const val RESET_BODY = "Your recovery key opened your notes. Choose a new passphrase to finish. " +
        "Your old passphrase stops working, and your recovery key keeps working. " +
        "Devices already open keep working; the next time one asks for your passphrase, enter the new one."
    const val NEW_PASSPHRASE = "New passphrase"
    const val NEW_PASSPHRASE_PLACEHOLDER = "At least ${PassphrasePolicy.MINIMUM_LENGTH} characters"
    const val CONFIRM = "Confirm new passphrase"
    const val SAVE = "Save passphrase"
    const val SAVE_BUSY = "Saving…"
    const val CANCEL = "Cancel"

    const val MISMATCH = "The two passphrases don’t match."
    const val OFFLINE = "You’re offline. Setting a new passphrase needs a connection. Nothing has changed yet."
    const val CHANGED_ELSEWHERE =
        "Your passphrase was changed on another device. Choose Cancel, then unlock with it or use your recovery key again."
    const val MAY_NOT_HAVE_SAVED = "The new passphrase may not have saved. Try again. Your recovery key still works either way."
}
