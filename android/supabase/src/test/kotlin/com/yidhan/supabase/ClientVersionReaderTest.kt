package com.yidhan.supabase

import com.yidhan.core.sync.ClientVersionGuard
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.ClientVersionStatus
import com.yidhan.core.sync.ClientVersionUnknownReason
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private val account get() = webAccount("migrated")

class ClientVersionReaderTest {
    private fun read(
        vararg rows: JsonObject,
        answer: Scripted? = null,
    ): Pair<ClientVersionRead, List<String>> = runBlocking {
        val server = RecordingServer(account).apply { account(account.name).tables["schema_version"] = rows.toList() }
        val gateway = server.gateway(MemoryStorage()).also { it.signIn(account.name, PASSWORD) }
        answer?.let { server.script("schema_version", it) }
        val result = gateway.clientVersionReader.read()
        result to server.lines.drop(1)
    }

    @Test
    fun `reads min_android_version in a separate request from version`() {
        val (result, lines) = read(JsonObject(mapOf("version" to JsonPrimitive(2), "min_android_version" to JsonPrimitive(3))))
        assertEquals(listOf("GET /rest/v1/schema_version?select=min_android_version"), lines)
        assertEquals(ClientVersionRead.MinVersion(3), result)
        assertEquals(ClientVersionStatus.ClientOutdated(1, 3), ClientVersionGuard.classify(result, clientVersion = 1))
        assertEquals(ClientVersionStatus.Ok(3, 3), ClientVersionGuard.classify(result, clientVersion = 3))
    }

    @Test
    fun `42703 missing column fails open and never blocks`() {
        val (result, lines) = read(answer = Scripted.Reply(400, "42703", """column schema_version.min_android_version does not exist"""))
        assertEquals(listOf("GET /rest/v1/schema_version?select=min_android_version"), lines)
        val status = ClientVersionGuard.classify(result, clientVersion = 1)
        assertEquals(ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED), status)
        assertFalse(ClientVersionGuard.blocksSends(status))
    }
}
