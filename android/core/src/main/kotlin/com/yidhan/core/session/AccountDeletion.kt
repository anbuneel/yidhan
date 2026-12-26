package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.vault.VaultProcedureException
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import kotlin.math.ceil

// Account deletion over the server flow the web uses (`src/services/accountDeletion.ts`):
//
// - `confirm-sensitive-action` checks a password, or emails a code and checks it, and returns a
//   token that works once, for ten minutes.
// - `request_account_deletion` takes the token and sets the deletion for 14 days later. Without
//   a fresh token for the caller it refuses.
// - `cancel_account_deletion` cancels.

/** The account's row in `account_deletion_requests`. */
data class AccountDeletionStatus(
    /** The server's word: `pending`, `processing`, `cancelled`, `released` or `failed`. */
    val status: String?,
    /** When the server may delete the account. */
    val releaseAt: Instant,
    val isCancelled: Boolean,
) {
    /** `isActiveAccountDeletionRequest` on the web. A failed one waits for its next try. */
    val isActive get() = !isCancelled && status in setOf("pending", "processing", "failed")

    /** Days left, rounded up, never below zero (`calculateDaysUntilRelease`). */
    fun daysRemaining(now: Instant): Int {
        val days = Duration.between(now, releaseAt).toMillis() / Duration.ofDays(1).toMillis().toDouble()
        return ceil(days).toInt().coerceAtLeast(0)
    }
}

/** How the account proves it is the reader before a deletion request. */
data class DeletionIdentity(
    /**
     * Null for an account with a password, which it types. Otherwise the name of the provider it
     * signs in with: the server emails a code to [email] and checks it.
     */
    val codeProvider: String?,
    val email: String?,
) {
    val usesCode get() = codeProvider != null

    override fun toString() = "DeletionIdentity"

    companion object {
        /** The web's rule (`ReAuthModal.tsx`). [provider] and [identities] are the server's. */
        fun of(provider: String?, identities: List<String>, email: String?): DeletionIdentity {
            val isOAuth = provider == "google" || provider == "github" || identities.any { it != "email" }
            val label = when (provider) {
                "google" -> "Google"
                "github" -> "GitHub"
                else -> "your sign-in provider"
            }
            return DeletionIdentity(label.takeIf { isOAuth }, email)
        }
    }
}

/** The token `confirm-sensitive-action` returned, and whose it is. Only a gateway makes one. */
class DeletionConfirmation(val userId: LowercaseUuid, val token: String) {
    override fun toString() = "DeletionConfirmation"
}

/** Why a deletion step stopped. It never holds the server's words. */
class AccountDeletionException(val reason: Reason) : Exception(reason.name) {
    enum class Reason {
        /** The password or the code was wrong. */
        VERIFICATION_FAILED,
        CODE_NOT_SENT,

        /** The token was missing, used, too old or another user's. Nothing was requested. */
        CONFIRMATION_REFUSED,

        /** The server is deleting the account now. */
        ALREADY_PROCESSING,
    }
}

/**
 * The deletion calls. Each names the user it is for, and sends nothing when someone else is
 * signed in: it throws [VaultProcedureException.Reason.ACCOUNT_CHANGED].
 */
interface AccountDeletionGateway {
    /** How this account proves itself, from a fresh read of it. */
    suspend fun identity(userId: LowercaseUuid): DeletionIdentity

    /** The account's request, or null when it never made one. */
    suspend fun status(userId: LowercaseUuid): AccountDeletionStatus?

    /** The server checks the password. */
    suspend fun confirmPassword(userId: LowercaseUuid, password: String): DeletionConfirmation

    /** The server emails a code. */
    suspend fun sendCode(userId: LowercaseUuid)

    /** The server checks the code. */
    suspend fun confirmCode(userId: LowercaseUuid, code: String): DeletionConfirmation

    /** Uses [confirmation] up. */
    suspend fun request(confirmation: DeletionConfirmation): AccountDeletionStatus

    /** Works when there is nothing to cancel, too. */
    suspend fun cancel(userId: LowercaseUuid)
}

/**
 * The words, from `LettingGoModal.tsx`, `ReAuthModal.tsx`, `WelcomeBackPrompt.tsx` and
 * `deletionCopy.ts`. No line holds a password, a code or a server message.
 */
object DeletionCopy {
    /** Between "Let go" and the deletion (`request_account_deletion`). */
    val GRACE: Duration = Duration.ofDays(14)

    /** In settings. */
    const val SECTION = "Account"
    const val LET_GO_LINK = "Let go of Yidhan"

    const val TITLE = "Letting go"
    const val CHECKING = "Checking…"
    const val RETRY = "Try again"
    fun willBeDeleted(date: String) = "Your account and notes will be deleted on $date."
    const val EXPLANATION = "Until then, you can sign back in and choose “Stay” to cancel. " +
        "After that date, your account and notes are permanently deleted."
    const val KEEPSAKES_TITLE = "Download your notes first (optional)"
    const val KEEPSAKES_BODY = "Your notes are yours to keep. Use Export in Settings before you go."
    const val CANCEL = "Cancel"
    const val LET_GO = "Let go"

    /** After "Let go", when this phone holds something the server does not. The web asks nothing here. */
    const val UNSENT_TITLE = "Let go of unsent changes?"
    const val LET_GO_ANYWAY = "Let go anyway"
    fun unsentBody(work: UnsentWork, date: String) = SignOutCopy.unsent(work) +
        "Letting go signs you out and deletes them from this phone, and they cannot be recovered. " +
        "You can sign in again before $date and choose “$STAY” to keep your account, but that does not bring them back."

    const val REAUTH_TITLE = "Confirm it’s you"
    const val REAUTH_BODY = "Before you begin your departure, please confirm it’s you."
    fun codeBody(provider: String, email: String?) =
        "You signed in with $provider. We’ll send a one-time code to ${email ?: "your account email"} before beginning departure."
    const val PASSWORD = "Your password"
    const val PASSWORD_PLACEHOLDER = "Enter your password"
    const val CODE = "Verification code"
    const val CODE_PLACEHOLDER = "Enter the code from your email"
    const val SEND_CODE = "Send code"
    const val CONFIRM = "Confirm"
    const val VERIFYING = "Verifying..."
    const val EMPTY_PASSWORD = "Please enter your password"
    const val EMPTY_CODE = "Please enter the verification code"
    const val WRONG_SECRET = "That doesn’t seem right. Try again?"
    const val CODE_NOT_SENT = "Could not send verification code"
    const val CONFIRMATION_REFUSED = "That confirmation is no longer valid. Confirm it’s you again."
    const val ALREADY_PROCESSING = "Account deletion is already being processed."
    const val OFFLINE = "You’re offline. Try again once you’re back online."
    const val GENERIC = "Something went wrong. Please try again."

    /** On the sign-in screen, after the request. */
    fun farewell(date: String) = "Your account will be deleted on $date. Sign in before then to cancel."

    const val WELCOME_BACK_TITLE = "Welcome back"
    const val SET_TO_BE_DELETED = "Your account is set to be deleted."
    fun deletedIn(days: Int): String {
        val at = if (days <= 0) "Deleted today" else "Deleted in $days ${if (days == 1) "day" else "days"}"
        return "$at, unless you choose Stay."
    }
    const val CONTINUE_LETTING_GO = "Continue letting go"
    const val STAY = "Stay"
    const val STAYING = "Staying..."
    const val WELCOME_HOME = "Welcome home"

    /** "10 December 2026", in the phone's own order and language. */
    fun date(at: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String =
        DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG).withLocale(locale).format(at.atZone(zone))

    /** Never the error's own text. */
    fun of(error: Exception): String = when {
        error is AccountDeletionException -> when (error.reason) {
            AccountDeletionException.Reason.VERIFICATION_FAILED -> WRONG_SECRET
            AccountDeletionException.Reason.CODE_NOT_SENT -> CODE_NOT_SENT
            AccountDeletionException.Reason.CONFIRMATION_REFUSED -> CONFIRMATION_REFUSED
            AccountDeletionException.Reason.ALREADY_PROCESSING -> ALREADY_PROCESSING
        }
        error is AuthGatewayException && error.reason == AuthGatewayException.Reason.NETWORK -> OFFLINE
        else -> GENERIC
    }
}
