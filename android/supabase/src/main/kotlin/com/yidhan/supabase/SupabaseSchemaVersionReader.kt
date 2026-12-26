package com.yidhan.supabase

import com.yidhan.core.session.AuthGatewayException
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
