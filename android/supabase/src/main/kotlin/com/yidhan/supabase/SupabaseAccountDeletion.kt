package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AccountDeletionException
import com.yidhan.core.session.AccountDeletionException.Reason
import com.yidhan.core.session.AccountDeletionGateway
import com.yidhan.core.session.AccountDeletionStatus
import com.yidhan.core.session.DeletionConfirmation
import com.yidhan.core.session.DeletionIdentity
import com.yidhan.core.vault.VaultProcedureException
import java.time.OffsetDateTime
import java.time.format.DateTimeParseException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * [AccountDeletionGateway] over the server flow the web uses
 * (`src/services/accountDeletion.ts`). Each call takes the stored session, sends nothing when it
 * is not the user's, and is sent once. No error holds the server's words.
 */
internal class SupabaseAccountDeletion(private val api: AuthApi, private val sessions: AuthSessions) : AccountDeletionGateway {
    override suspend fun identity(userId: LowercaseUuid): DeletionIdentity {
        val user = api.user(token(userId))
        if (!user.isSuccess) throw serverError()
        val provider = (user["app_metadata"] as? JsonObject)?.get("provider").text
        val identities = (user["identities"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonObject)?.get("provider").text }
        return DeletionIdentity.of(provider, identities, user["email"].text)
    }

    override suspend fun status(userId: LowercaseUuid): AccountDeletionStatus? =
        api.table(token(userId), "account_deletion_requests?select=*&user_id=eq.$userId").firstRow()?.let(::status)

    override suspend fun confirmPassword(userId: LowercaseUuid, password: String) = confirm(userId, "password", "password" to password)

    override suspend fun sendCode(userId: LowercaseUuid) {
        val reply = api.function(token(userId), CONFIRM, "action" to ACTION, "method" to "email_otp_start")
        if (!reply.isSuccess || reply["otpSent"] != JsonPrimitive(true)) throw AccountDeletionException(Reason.CODE_NOT_SENT)
    }

    override suspend fun confirmCode(userId: LowercaseUuid, code: String) = confirm(userId, "email_otp_verify", "otp" to code)

    private suspend fun confirm(userId: LowercaseUuid, method: String, secret: Pair<String, String>): DeletionConfirmation {
        val reply = api.function(token(userId), CONFIRM, "action" to ACTION, "method" to method, secret)
        // The function's answer to a wrong password or code. It is not a refused session, so it
        // must not end one.
        if (reply.status == 401) throw AccountDeletionException(Reason.VERIFICATION_FAILED)
        val token = reply["confirmationToken"].text
        if (!reply.isSuccess || token.isNullOrEmpty()) throw serverError()
        return DeletionConfirmation(userId, token)
    }

    override suspend fun request(confirmation: DeletionConfirmation): AccountDeletionStatus {
        val reply = api.rpc(token(confirmation.userId), "request_account_deletion", "confirmation_token" to confirmation.token)
        when (reply.errorCode) {
            "42501" -> throw AccountDeletionException(Reason.CONFIRMATION_REFUSED)
            "55000" -> throw AccountDeletionException(Reason.ALREADY_PROCESSING)
        }
        return status(reply.returnedRow() ?: throw serverError())
    }

    override suspend fun cancel(userId: LowercaseUuid) {
        api.rpc(token(userId), "cancel_account_deletion").returnedRow()
    }

    private suspend fun token(userId: LowercaseUuid): String {
        val session = sessions.live()
        if (session.userId != userId) throw VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED)
        return session.accessToken
    }

    private fun status(row: JsonObject) = AccountDeletionStatus(
        status = row["status"].text,
        releaseAt = try {
            OffsetDateTime.parse(row["release_at"].text.orEmpty()).toInstant()
        } catch (_: DateTimeParseException) {
            throw serverError()
        },
        isCancelled = row["cancelled_at"].text != null,
    )

    private companion object {
        const val CONFIRM = "confirm-sensitive-action"
        const val ACTION = "account_deletion"
    }
}
