package com.yidhan.core.session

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
 * `src/services/vaultUnlock.ts`. Unlocking with a recovery key comes with K6-1, so nothing
 * here offers it.
 */
object UnlockCopy {
    const val TITLE = "Unlock your notes"
    const val BODY = "Enter your passphrase to decrypt and access your notes. Without a recovery key, a forgotten passphrase cannot be recovered."
    const val FIELD_LABEL = "Passphrase"
    const val PLACEHOLDER = "Enter your passphrase"
    const val BUTTON = "Unlock"
    const val BUTTON_BUSY = "Unlocking..."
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
