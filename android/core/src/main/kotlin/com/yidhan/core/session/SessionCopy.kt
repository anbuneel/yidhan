package com.yidhan.core.session

import com.yidhan.core.sync.SyncLine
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
        else -> GENERIC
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

    /** [isOffline]: checked against the copy on this phone, which does not know a passphrase that was changed elsewhere since. */
    fun wrongPassphrase(attemptsRemaining: Int, isOffline: Boolean = false): String {
        val attempts = if (attemptsRemaining == 1) "attempt" else "attempts"
        val text = "Incorrect passphrase. $attemptsRemaining $attempts remaining before a short lockout."
        return if (isOffline) "$text You’re offline: a passphrase changed on another device works here once you’re back online." else text
    }

    /** The notes were opened without a connection, and the server has just said this. */
    const val CHANGED_ELSEWHERE = "Your passphrase was changed on another device. Unlock with the new one."

    fun lockedOut(seconds: Int) = "Too many incorrect attempts. Try again in ${seconds}s."

    fun lockedButton(seconds: Int) = "Locked for ${seconds}s"

    const val INCOMPLETE_KEY_CHECK = "Unlock failed: Vault metadata is incomplete. Please sign out and sign back in."
    const val UNSUPPORTED_KEY_CHECK_FORMAT = "Unlock failed: Vault metadata uses an unsupported format. Please sign out and sign back in."
    const val INVALID_SALT = "Unlock failed: Invalid salt length"
    const val NETWORK = "Unlock failed: ${SignInErrorText.NETWORK}"
    const val GENERIC = "Unlock failed: ${SignInErrorText.GENERIC}"

    /** The account has a key, and it is not where every app now reads it. */
    const val KEY_NOT_IN_TABLE =
        "Could not reach your account. Nothing has changed. If it keeps happening, write to us at yidhan.vercel.app/support."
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

/**
 * New account setup, from `src/components/PassphraseSetup.tsx` and `RecoveryKeyKit.tsx`. Only
 * [kit] ever holds the recovery key, and no line holds the passphrase or a server message.
 */
object SetupCopy {
    fun step(number: Int) = "Step $number of 2"

    const val SUGGESTED_TITLE = "Save your passphrase"
    const val SUGGESTED_BODY = "These six words open your notes on any device. Keep them in a password manager or on paper. " +
        "Yidhan never sees them, so we can’t get them back for you."
    /** For TalkBack: the words without the hyphens. */
    fun spokenSuggestion(suggestion: String) = "Your passphrase: ${suggestion.replace("-", " ")}"
    const val OWN_TITLE = "Choose a passphrase"
    const val OWN_BODY = "It opens your notes on any device, and Yidhan never sees it. Next, you’ll save a recovery key in case you forget it."
    const val TAGS_NOTICE = "Tag names are not encrypted; only note titles and content are."
    const val CONTINUE = "Continue"
    const val PREPARING = "Preparing…"

    const val ANOTHER = "Another one"
    const val TYPE_OWN = "Type my own instead"
    const val USE_SUGGESTION = "Use a passphrase made for me"

    const val PASSPHRASE = "Passphrase"
    const val PASSPHRASE_PLACEHOLDER = "At least ${PassphrasePolicy.MINIMUM_LENGTH} characters"
    const val CONFIRM = "Confirm passphrase"
    const val CONFIRM_PLACEHOLDER = "Type it again"
    const val NOT_MATCHING_YET = "These don’t match yet."
    const val MISMATCH = "The two passphrases don’t match."
    fun strength(label: String) = "Strength: $label"

    // Two of the suggested words typed back (`PassphraseCheck.tsx`).
    const val CHECK_TITLE = "Check your copy"
    const val CHECK_BODY = "Look at the passphrase you saved and type these two words."

    /** [position] counts from 0. */
    fun word(position: Int) = "Word ${position + 1}"
    const val WRONG_WORDS = "Those words don’t match. Check the copy you saved."
    const val OPEN = "Open my notes"
    const val OPENING = "Saving…"
    const val SHOW_WORDS_AGAIN = "Show the words again"

    const val KEY_TITLE = "Your recovery key"
    const val KEY_BODY = "Write it down, or keep it in a password manager. Yidhan can’t show it again. " +
        "With it, you can open your notes if you forget your passphrase."
    const val COPY = "Copy"
    const val COPIED = "Copied"
    const val SHARE = "Share"
    const val SAVED = "I’ve saved it"
    const val BACK = "Back"

    const val CONFIRM_KEY_TITLE = "Confirm your recovery key"
    const val CONFIRM_KEY_BODY = "Enter the key you saved. This checks that you have it before it starts working."
    const val KEY = "Recovery key"
    const val KEY_NOT_MATCHING_YET = "This doesn’t match yet."
    const val SAVE_KEY = "Save recovery key"
    const val SAVING_KEY = "Saving…"
    const val SHOW_AGAIN = "Show the key again"

    const val OFFLINE = "You’re offline. Finishing setup needs a connection. Try again once you’re back online."
    const val SET_UP_ELSEWHERE = "This account was set up on another device. Unlock it with that passphrase."
    const val FAILED = "Setup didn’t finish. Try again."
    const val CHANGED_WHILE_SAVING = "Your account changed while this was saving. Nothing was saved. Try again."
    const val NOT_SAVED_YET = "Your setup is not saved yet. Try again. What you saved stays the same."

    /** What Share hands over, as the web's printed sheet. */
    fun kit(recoveryKey: String) = """
        |Yidhan recovery key
        |
        |$recoveryKey
        |
        |If you forget your passphrase, choose “Use your recovery key” on the unlock screen and enter this key. Keep it somewhere safe. Anyone with it can open your notes.
    """.trimMargin()
}

/** The question before a sign-out that would lose something (`SignOutCopy` in `SignOutConfirmation.swift`). */
object SignOutCopy {
    const val TITLE = "Sign out of this phone?"
    const val ANYWAY = "Sign out anyway"
    const val CANCEL = "Cancel"

    fun body(work: UnsentWork): String =
        unsent(work) + "Signing out deletes them from this phone, and they cannot be recovered."

    /** What has not reached the server, and how it can. */
    internal fun unsent(work: UnsentWork): String {
        val what = when (work) {
            is UnsentWork.Notes -> if (work.count == 1) "1 note has changes" else "${work.count} notes have changes"
            is UnsentWork.OtherChanges -> "This phone has tag changes"
            UnsentWork.Unknown, UnsentWork.Nothing -> "This phone may hold changes"
        }
        val hasBlocked = (work as? UnsentWork.Notes)?.hasBlocked ?: (work as? UnsentWork.OtherChanges)?.hasBlocked
        val how = when (hasBlocked) {
            false -> "They sync when this phone is online. "
            true -> "Some are blocked, and a connection alone does not send them: choose “${SyncLine.RETRY}” in the library first. "
            // What cannot be read is promised nothing.
            null -> ""
        }
        return "$what that have not reached the server yet. $how"
    }
}
