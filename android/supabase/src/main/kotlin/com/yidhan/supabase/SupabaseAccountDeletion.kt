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
 * is not the user's. No error holds the server's words.
 */
internal class SupabaseAccountDeletion(private val api: AuthApi, private val sessions: AuthSessions) : AccountDeletionGateway {
    override suspend fun identity(userId: LowercaseUuid): DeletionIdentity {
        val user = sessions.send(userId) { api.user(it) }
        if (!user.isSuccess) throw serverError()
        val provider = (user["app_metadata"] as? JsonObject)?.get("provider").text
        val identities = (user["identities"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonObject)?.get("provider").text }
        return DeletionIdentity.of(provider, identities, user["email"].text)
    }

    override suspend fun status(userId: LowercaseUuid): AccountDeletionStatus? =
        database(userId) { api.table(it, "account_deletion_requests?select=*&user_id=eq.$userId") }.rows().firstOrNull()?.let(::status)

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
        val reply = database(confirmation.userId) { api.rpc(it, "request_account_deletion", "confirmation_token" to confirmation.token) }
        when (reply.errorCode) {
            "42501" -> throw AccountDeletionException(Reason.CONFIRMATION_REFUSED)
            "55000" -> throw AccountDeletionException(Reason.ALREADY_PROCESSING)
        }
        return status(reply.returnedRow() ?: throw serverError())
    }

    override suspend fun cancel(userId: LowercaseUuid) {
        val reply = database(userId) { api.rpc(it, "cancel_account_deletion") }
        if (reply.errorCode == "55000") throw AccountDeletionException(Reason.ALREADY_PROCESSING)
        reply.returnedRow()
    }

    /**
     * 401 is PostgREST's word for a bad token, and nothing has run then, so it is sent again
     * after a refresh. A 403 is `42501`, a refused confirmation: not the end of the session.
     */
    private suspend fun database(userId: LowercaseUuid, request: suspend (accessToken: String) -> AuthReply): AuthReply =
        sessions.send(userId, isRefused = { it.status == 401 }, request)

    /** For the Edge Function, whose 401 can also mean a wrong password, so it is sent only once. */
    private suspend fun token(userId: LowercaseUuid): String {
        sessions.beforeRequests()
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
