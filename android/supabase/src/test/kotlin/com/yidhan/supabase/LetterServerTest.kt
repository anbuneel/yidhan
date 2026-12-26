package com.yidhan.supabase

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.textOrNull
import com.yidhan.core.letters.EncryptedLetter
import com.yidhan.core.letters.LetterCipher
import com.yidhan.core.letters.LetterExpiry
import com.yidhan.core.letters.LetterException
import com.yidhan.core.letters.LetterLink
import com.yidhan.core.letters.LetterPayload
import com.yidhan.core.letters.LetterRow
import com.yidhan.core.letters.LetterServer
import com.yidhan.core.letters.LetterServerException
import com.yidhan.core.letters.LetterServerException.Failure
import com.yidhan.core.letters.LetterSheet
import com.yidhan.core.letters.LetterSource
import com.yidhan.core.letters.LetterSourceRead
import com.yidhan.core.letters.LetterState
import com.yidhan.core.letters.LetterTag
import com.yidhan.core.letters.LetterToken
import com.yidhan.core.letters.LetterWrite
import com.yidhan.core.library.noteId
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import io.ktor.http.Url
import java.io.File
import java.net.URI
import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

private val account get() = webAccount("migrated")
private val other get() = webAccount("migrated-other-user")
private val START = Instant.parse("2027-01-15T08:00:00.250Z")
private const val TOKEN = "AAAAAAAAAAAAAAAAAAAAAA"

/**
 * The project's `note_shares`, for writes: `unique(note_id)`, the columns' defaults, and the trigger that
 * caps an end at 30 days. A filter it does not know fails the test.
 */
private class SharesTable(private val server: RecordingServer) {
    private val tables = server.account(account.name).tables
    var rows: List<JsonObject>
        get() = tables["note_shares"].orEmpty()
        set(value) {
            tables["note_shares"] = value
        }

    init {
        server.onTableWrite = ::write
    }

    private fun error(status: Int, code: String, message: String) =
        status to JsonObject(mapOf("code" to JsonPrimitive(code), "message" to JsonPrimitive(message)))

    private fun write(request: Recorded): Pair<Int, JsonElement> {
        val (method, path) = request.line.split(" ")
        val body = Json.parseToJsonElement(request.body).jsonObject
        val query = Url("https://x.test$path").parameters
        check(path.startsWith("/rest/v1/note_shares?"))
        val end = body.textOrNullIfMissing("expires_at")?.let(::time)
        if (end != null && end > START + Duration.ofDays(30)) return error(400, "23514", "Share links cannot expire more than 30 days from now.")
        val changed = if (method == "POST") {
            check(query.names() == setOf("select"))
            if (rows.any { it["note_id"] == body["note_id"] }) return error(409, "23505", "duplicate key value: $body")
            listOf(JsonObject(mapOf("id" to JsonPrimitive(noteId(900 + rows.size).value), "user_id" to JsonPrimitive(account.userId.value), "revoked_at" to JsonNull) + body))
                .also { rows = rows + it }
        } else {
            check(method == "PATCH")
            val matching = rows.filter { row ->
                query.entries().filter { it.key != "select" }.all { (column, values) ->
                    val (operator, value) = values.single().split(".", limit = 2)
                    when (operator) {
                        "eq" -> row.text(column) == value
                        "is" -> value == "null" && row.getValue(column) is JsonNull
                        "gt" -> time(row.text(column)) > time(value)
                        else -> error("unknown filter $operator")
                    }
                }
            }
            val after = matching.map { JsonObject(it + body) }
            rows = rows.filter { it !in matching } + after
            after
        }
        return 200 to if ("select" in query.names()) JsonArray(changed) else JsonObject(emptyMap())
    }

    private fun JsonObject.textOrNullIfMissing(column: String) = if (column in this) textOrNull(column) else null
    private fun time(text: String) = OffsetDateTime.parse(text).toInstant()
}

/** The letter requests as they go out, and the sheet over them, from the note to the row that the web opens. */
class LetterServerTest {
    private val server = RecordingServer(account, other)
    private val shares = SharesTable(server)
    private val storage = MemoryStorage()
    private val letter = LetterCipher.create(LetterPayload("Fake", "<p>Fake</p>", emptyList(), START))
    private val write = LetterWrite(letter.token, letter.encrypted, LetterExpiry.THIRTY_DAYS.from(START))
    private val row = LetterRow(noteId(900), noteId(1), TOKEN, letter.encrypted, null, isStopped = false)

    private fun letters() = assertNotNull(gateway.letterServer(account.userId, TestAccountSetting(account.userId)))
    private val gateway by lazy { server.gateway(storage) }
    private val sent get() = server.lines.filter { "note_shares" in it }

    private val every = listOf<Pair<String, suspend LetterServer.() -> Unit>>(
        "GET /rest/v1/note_shares?select=*&note_id=eq.${noteId(1)}" to { letter(noteId(1)) },
        "POST /rest/v1/note_shares?select=*" to { insert(noteId(1), write) },
        "PATCH /rest/v1/note_shares?id=eq.${noteId(900)}&share_token=eq.$TOKEN&select=*" to { replace(row, write) },
        "PATCH /rest/v1/note_shares?note_id=eq.${noteId(1)}&revoked_at=is.null&share_token=eq.$TOKEN" to { stop(row, START) },
        "PATCH /rest/v1/note_shares?note_id=eq.${noteId(1)}&revoked_at=is.null&share_token=eq.$TOKEN" +
            "&expires_at=gt.2027-01-15T08%3A00%3A00.250Z&select=*" to { changeExpiry(row, LetterExpiry.ONE_DAY, START) },
    )

    // Where nothing goes out

    @Test
    fun `an account that may not edit makes no letter`() {
        assertNull(gateway.letterServer(account.userId, TestAccountSetting(null)))
        assertNull(gateway.letterServer(account.userId, TestAccountSetting(other.userId)))
    }

    @Test
    fun `nothing is sent for anyone but the signed-in user`() = runBlocking {
        val letters = letters()
        for ((name, request) in every) assertEquals(Failure.SESSION_ENDED, assertFailsWith<LetterServerException>(name) { letters.request() }.failure)
        gateway.signIn(other.name, PASSWORD)
        for ((name, request) in every) assertEquals(Failure.SESSION_ENDED, assertFailsWith<LetterServerException>(name) { letters.request() }.failure)
        assertEquals(emptyList(), sent)
    }

    // The requests

    @Test
    fun `each request names its letter, and none names a user`() = runBlocking {
        gateway.signIn(account.name, PASSWORD)
        val letters = letters()
        for ((_, request) in every) {
            shares.rows = listOf(JsonObject(fields(TOKEN) + ("id" to JsonPrimitive(noteId(900).value))))
            if (request === every[1].second) shares.rows = emptyList()
            letters.request()
        }
        assertEquals(every.map { it.first }, sent)
        assertEquals(emptyList(), server.violations)
        val bodies = server.requests.filter { it.isTableWrite }.map { Json.parseToJsonElement(it.body).jsonObject }
        val columns = setOf("share_token", "encrypted_payload", "iv", "encryption_version", "expires_at")
        assertEquals(listOf(columns + "note_id", columns + "revoked_at", setOf("revoked_at"), setOf("expires_at")), bodies.map { it.keys })
        assertEquals(JsonNull, bodies[1]["revoked_at"])
        assertEquals("2027-01-15T08:00:00.250Z", bodies[2].text("revoked_at"))
        assertEquals("2027-01-16T08:00:00.250Z", bodies[3].text("expires_at"))
    }

    private fun fields(token: String) = mapOf(
        "note_id" to JsonPrimitive(noteId(1).value), "share_token" to JsonPrimitive(token), "encrypted_payload" to JsonPrimitive("YQ=="), "iv" to JsonPrimitive("YQ=="),
        "encryption_version" to JsonPrimitive(1), "expires_at" to JsonPrimitive("2027-01-17T08:00:00.123456+00:00"), "revoked_at" to JsonNull,
    )

    // The answers

    @Test
    fun `each refusal is told apart, and carries nothing the server said`() = runBlocking {
        gateway.signIn(account.name, PASSWORD)
        val letters = letters()
        for ((line, request) in every) {
            for ((reply, failure) in listOf(
                Scripted.Reply(409, "23505", "fake words $TOKEN") to Failure.ALREADY_THERE,
                Scripted.Reply(400, "23514", "fake words $TOKEN") to Failure.TOO_LONG,
                Scripted.Reply(403, "42501", "fake words $TOKEN") to Failure.REFUSED,
                Scripted.Reply(503, "", "fake words $TOKEN") to Failure.UNCLEAR,
                Scripted.NoConnection to Failure.NO_ANSWER,
            )) {
                server.script(if (line.startsWith("GET")) "note_shares" else line, reply)
                val error = assertFailsWith<LetterServerException>(line) { letters.request() }
                assertEquals(failure, error.failure, line)
                assertEquals(failure.name, error.message)
                assertNull(error.cause)
                assertEquals(emptyList(), error.suppressed.toList())
            }
        }
        assertNotNull(storage.text)
        // Rows that do not read, and more than one.
        for (rows in listOf(listOf(JsonObject(emptyMap())), List(2) { JsonObject(fields(TOKEN) + ("id" to JsonPrimitive(noteId(900 + it).value))) })) {
            shares.rows = rows.map { JsonObject(mapOf("note_id" to JsonPrimitive(noteId(1).value)) + it) }
            assertEquals(Failure.UNCLEAR, assertFailsWith<LetterServerException> { letters.letter(noteId(1)) }.failure)
        }
        // No row had that letter.
        shares.rows = listOf(JsonObject(fields("BBBBBBBBBBBBBBBBBBBBBB") + ("id" to JsonPrimitive(noteId(900).value))))
        for ((_, request) in listOf(every[2], every[4])) assertEquals(Failure.ROW_CHANGED, assertFailsWith<LetterServerException> { letters.request() }.failure)
        letters.stop(row, START)
        assertEquals(JsonNull, shares.rows.single()["revoked_at"])

        server.revoke(account.name)
        server.script(REFRESH, Scripted.Reply(400, "session_not_found"))
        assertEquals(Failure.SESSION_ENDED, assertFailsWith<LetterServerException> { letters.letter(noteId(1)) }.failure)
        assertNull(storage.text)
    }

    // The sheet over the real requests

    private class Case(val name: String, val title: String, val html: String, val includesTitle: Boolean, val isSharedAgain: Boolean)

    private val cases = listOf(
        Case(
            "tags-and-blocks", "Fake letter from Android",
            "<h2>Fake heading</h2><p>Fake <strong>bold</strong> and <a href=\"https://example.test/?a=1&amp;b=2\">link</a></p>" +
                "<ul><li><p>Fake item</p></li></ul>", includesTitle = false, isSharedAgain = false,
        ),
        Case(
            "slug-quote-code-reshared", "Fake Quiet Notes: “quotes”, emoji 🌿 and 日本語",
            "<blockquote><p>Fake quoted line</p></blockquote><pre><code>fake &lt;code&gt; line</code></pre><ol><li><p>Fake first</p></li><li><p>Fake second</p></li></ol>" +
                "<hr><p>Fake end, with a \"quote\" and a tab\tinside.</p>",
            includesTitle = true, isSharedAgain = true,
        ),
    )
    private val tags = listOf(LetterTag("letters", "plum"), LetterTag("quiet", "sage"))

    private suspend fun CoroutineScope.sheet(number: Int, case: Case): LetterSheet {
        val session = appSession(gateway)
        session.start().join()
        if (session.state.value.user == null) session.signIn(account.name, PASSWORD).join()
        session.unlock(account.passphrase.toCharArray()).join()
        val source = LetterSource(case.title, case.html, tags, "hash")
        return LetterSheet(noteId(number), letters(), { LetterSourceRead.Ready(source) }, session.keyHolder, this, { START }).apply {
            load()!!.join()
            setIncludesTitle(case.includesTitle)
        }
    }

    private suspend fun LetterSheet.made(): String {
        create()!!.join()
        return assertNotNull(state.value.link, "${state.value.problem}")
    }

    private fun build(): JsonObject = runBlocking {
        val made = cases.mapIndexed { index, case ->
            val sheet = sheet(index + 1, case)
            val first = sheet.made()
            val link = if (case.isSharedAgain) sheet.made() else first
            sheet.close()
            val row = shares.rows.single { it.text("note_id") == noteId(index + 1).value }
            JsonObject(
                buildMap {
                    put("name", JsonPrimitive(case.name))
                    put("link", JsonPrimitive(link))
                    if (link != first) put("oldToken", JsonPrimitive(parse(first).token.value))
                    put("row", row.pick("share_token", "encrypted_payload", "iv", "encryption_version", "expires_at", "revoked_at"))
                    put("note", JsonObject(mapOf(
                        "title" to JsonPrimitive(case.title), "content" to JsonPrimitive(case.html),
                        "tags" to JsonArray(tags.map { JsonObject(mapOf("name" to JsonPrimitive(it.name), "color" to JsonPrimitive(it.color))) }),
                    )))
                },
            )
        }
        JsonObject(mapOf("about" to JsonPrimitive(ABOUT), "letters" to JsonArray(made)))
    }

    private fun parse(link: String) = assertNotNull(LetterLink.parse(URI(link).rawPath, URI(link).rawFragment))

    private fun check(entry: JsonObject) {
        val (row, note) = entry.obj("row") to entry.obj("note")
        val parts = parse(entry.text("link"))
        assertEquals(row.text("share_token"), parts.token.value)
        assertEquals(JsonNull, row["revoked_at"])
        val sealed = EncryptedLetter(row.text("encrypted_payload"), row.text("iv"), 1)
        val payload = LetterCipher.decrypt(sealed, parts.token, parts.key)
        assertEquals(note.text("title") to note.text("content"), payload.title to payload.content)
        assertEquals(note.list("tags").map { LetterTag(it.text("name"), it.text("color")) }, payload.tags)
        val old = entry["oldToken"]?.let { entry.text("oldToken") } ?: return
        assertNotEquals(old, parts.token.value)
        assertFailsWith<LetterException> { LetterCipher.decrypt(sealed, assertNotNull(LetterToken.parse(old)), parts.key) }
    }

    @Test
    fun `the key and the link are in no request`() = runBlocking {
        val sheet = sheet(1, cases[1])
        val link = sheet.made()
        sheet.changeExpiry(LetterExpiry.ONE_DAY)!!.join()
        sheet.stop()!!.join()
        assertEquals(LetterState.Stopped, sheet.state.value.letter)
        val key = link.substringAfter("#k=")
        val bytes = assertNotNull(java.util.Base64.getUrlDecoder().decode(key))
        val spellings = listOf(key, "#k=", LetterLink.ORIGIN, "fake-quiet-notes") + Base64.encode(bytes).trimEnd('=') + bytes.joinToString("") { "%02x".format(it) }
        for (request in server.requests) for (spelling in spellings) {
            assertFalse(spelling in request.line + request.headers + request.body, request.line)
        }
        assertEquals(emptyList(), server.violations)
    }

    @Test
    fun `the server's own cap is told as a clock that is ahead`() = runBlocking {
        val case = cases[0]
        val session = appSession(gateway).apply { start().join(); signIn(account.name, PASSWORD).join(); unlock(account.passphrase.toCharArray()).join() }
        val sheet = LetterSheet(noteId(1), letters(), { LetterSourceRead.Ready(LetterSource(case.title, case.html, tags, "hash")) }, session.keyHolder, this, { START + Duration.ofHours(1) })
        sheet.load()!!.join()
        sheet.setExpiry(LetterExpiry.THIRTY_DAYS)
        sheet.create()!!.join()
        assertEquals("CLOCK_AHEAD", sheet.state.value.problem?.name)
        assertEquals(1, sent.count { it.startsWith("POST") })
        sheet.setExpiry(LetterExpiry.SEVEN_DAYS)
        sheet.made()
        assertIs<LetterState.Live>(sheet.state.value.letter)
        Unit
    }

    /**
     * `kotlin-letter-rows.json`, which the web opens in `src/components/SwiftLetterRows.test.tsx`. The keys
     * are random, so the file is another each time it is written:
     *
     *     YIDHAN_WRITE_LETTER_ROWS=1 ./gradlew :supabase:testDebugUnitTest --tests '*LetterServerTest'
     */
    @Test
    fun `the letters in the files open here, and so do new ones`() {
        val folder = File("../../tests/contract-fixtures")
        val file = folder.resolve("kotlin-letter-rows.json")
        val fresh = build()
        if (System.getenv("YIDHAN_WRITE_LETTER_ROWS") == "1") file.writeText(Json { prettyPrint = true }.encodeToString(JsonObject.serializer(), fresh) + "\n")
        val kotlin = Fixtures.read(file)
        assertEquals(cases.map { it.name }, kotlin.list("letters").map { it.text("name") })
        assertTrue(kotlin.list("letters").all { it.text("link").startsWith("https://yidhan.vercel.app/s/") })
        for (letters in listOf(fresh, kotlin, Fixtures.read(folder.resolve("swift-letter-rows.json")))) letters.list("letters").forEach(::check)
    }

    private companion object {
        const val ABOUT = "Letters as the test's note_shares table held them after the Android sheet and its Supabase requests made them, with the link the sheet " +
            "showed. No server has them, and every value is fake. Written by LetterServerTest.kt."
    }
}
