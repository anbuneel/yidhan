package com.yidhan.supabase

import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGuard
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.core.sync.SchemaVersionRead.Nothing
import com.yidhan.core.sync.SchemaVersionRead.Refused
import com.yidhan.core.sync.SchemaVersionRead.Version
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private val account get() = webAccount("migrated")

/** `checkSchemaCompatibility` in `src/services/schemaVersion.test.ts`, with the real request. */
class SchemaVersionReaderTest {
    private fun row(version: JsonPrimitive) = JsonObject(mapOf("version" to version))

    private fun read(vararg rows: JsonObject, answer: Scripted? = null): SchemaVersionRead = runBlocking {
        val server = RecordingServer(account).apply { account(account.name).tables["schema_version"] = rows.toList() }
        val storage = MemoryStorage()
        val gateway = server.gateway(storage).also { it.signIn(account.name, PASSWORD) }
        answer?.let { server.script("schema_version", it) }
        gateway.schemaVersionReader.read().also {
            assertEquals(listOf("GET /rest/v1/schema_version?select=version"), server.lines.drop(1))
            assertEquals(emptyList(), server.violations)
            assertNotNull(storage.text)
        }
    }

    @Test
    fun `no usable answer is nothing, and signs nobody out`() {
        assertEquals(Nothing, read())
        for (version in listOf(JsonNull, JsonPrimitive("1"), JsonPrimitive(1.5), JsonPrimitive(true))) assertEquals(Nothing, read(row(version)), "$version")
        assertEquals(Nothing, read(row(JsonPrimitive(1)), answer = Scripted.NoConnection))
        assertEquals(Nothing, read(answer = Scripted.PretendOnly))
    }

    @Test
    fun `nobody signed in sends nothing`() = runBlocking {
        val server = RecordingServer(account)
        assertEquals(Nothing, server.gateway().schemaVersionReader.read())
        assertEquals(emptyList(), server.lines)
    }

    @Test
    fun `reads the applied version`() = assertEquals(Version(5), read(row(JsonPrimitive(5))))

    @Test
    fun `a missing table is a database that is behind, and any other refusal is not`() {
        val missing = read(answer = Scripted.Reply(404, "PGRST205", "Could not find the table 'public.schema_version' in the schema cache"))
        assertEquals(SchemaCompatibility.DatabaseBehind(0, SchemaGuard.REQUIRED_VERSION), SchemaGuard.classify(missing))
        val denied = read(answer = Scripted.Reply(403, "42501", "permission denied for table schema_version"))
        assertEquals(Refused("42501", "permission denied for table schema_version"), denied)
        assertEquals(SchemaCompatibility.Unknown, SchemaGuard.classify(denied))
    }
}
