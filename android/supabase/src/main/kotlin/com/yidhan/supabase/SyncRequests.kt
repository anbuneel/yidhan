package com.yidhan.supabase

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.MalformedRowException
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import java.net.URLEncoder

internal fun encoded(value: String): String = URLEncoder.encode(value, "UTF-8")

/** Sends sync's requests for one user, and says what went wrong in sync's own terms. */
internal class SyncRequests(private val sessions: AuthSessions, val userId: LowercaseUuid) {
    suspend fun send(request: suspend (accessToken: String) -> AuthReply): AuthReply {
        val reply = try {
            // 401 is PostgREST's word for a bad token. Its 403 is about the row, and is the answer.
            sessions.send(userId, isRefused = { it.status == 401 }, request)
        } catch (error: AuthGatewayException) {
            if (error.reason == AuthGatewayException.Reason.SESSION_REJECTED) throw SessionEndedException()
            // No connection, or no new token for now. Neither says anything about the change.
            throw SyncFailureException(SyncFailure.noAnswer())
        }
        if (!reply.isSuccess) throw SyncFailureException(SyncFailure(reply.errorMessage, reply.status, reply.errorCode))
        return reply
    }

    /** Runs [body], which sends and then reads the rows it got. */
    suspend fun <R> reading(body: suspend () -> R): R = try {
        body()
    } catch (_: AuthGatewayException) {
        throw unreadable()
    } catch (_: MalformedRowException) {
        throw unreadable()
    }

    /** A write may have landed. It is safe to send again. */
    fun unreadable() = SyncFailureException(SyncFailure("Unreadable answer from the server", askedToRetry = true))
}
