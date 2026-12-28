package com.yidhan.supabase

import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.ClientVersionReader
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.core.sync.SchemaVersionReader
import com.yidhan.core.vault.VaultProcedureException
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

/** The read in `checkSchemaCompatibility` (`src/services/schemaVersion.ts`). Every kind of trouble is "nothing". */
internal class SupabaseSchemaVersionReader(private val api: AuthApi, private val sessions: AuthSessions) : SchemaVersionReader {
    override suspend fun read(): SchemaVersionRead = try {
        val reply = sessions.send(isRefused = { it.status == 401 }) { api.table(it, "schema_version?select=version") }
        if (reply.isSuccess) {
            // The table holds one row.
            (reply.rows().singleOrNull()?.get("version") as? JsonPrimitive)?.takeUnless { it.isString }?.intOrNull
                ?.let(SchemaVersionRead::Version) ?: SchemaVersionRead.Nothing
        } else {
            SchemaVersionRead.Refused(reply.errorCode, reply.errorMessage)
        }
    } catch (_: AuthGatewayException) {
        SchemaVersionRead.Nothing
    } catch (_: VaultProcedureException) {
        // Someone else signed in while the token was refreshed.
        SchemaVersionRead.Nothing
    }
}

/**
 * Separate fail-open read of `schema_version.min_android_version` (P2 PR 4).
 * Never shares a query with `version`; a missing column (`42703`) fails open and never becomes `DatabaseBehind`.
 */
internal class SupabaseClientVersionReader(private val api: AuthApi, private val sessions: AuthSessions) : ClientVersionReader {
    override suspend fun read(): ClientVersionRead = try {
        val reply = sessions.send(isRefused = { it.status == 401 }) { api.table(it, "schema_version?select=min_android_version") }
        if (reply.isSuccess) {
            val rows = reply.rows()
            if (rows.size > 1) {
                ClientVersionRead.Refused("PGRST116", null)
            } else {
                val value = (rows.singleOrNull()?.get("min_android_version") as? JsonPrimitive)
                    ?.takeUnless { it.isString }?.intOrNull
                if (value != null && value >= 1) ClientVersionRead.MinVersion(value) else ClientVersionRead.NoUsableRow
            }
        } else {
            ClientVersionRead.Refused(reply.errorCode, reply.errorMessage)
        }
    } catch (error: AuthGatewayException) {
        if (error.reason == AuthGatewayException.Reason.NETWORK) ClientVersionRead.Offline else ClientVersionRead.Nothing
    } catch (_: VaultProcedureException) {
        ClientVersionRead.Nothing
    }
}
