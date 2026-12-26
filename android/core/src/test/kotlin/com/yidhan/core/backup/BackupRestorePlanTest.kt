package com.yidhan.core.backup

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.flag
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.export.WebJson
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.session.migrated
import java.io.File
import java.time.Instant
import java.time.ZoneId
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/** Against what the web's importer makes of the same files (`web-backup-restore.json`). What is refused comes first. */
class BackupRestorePlanTest {
    private val fixture = Fixtures.read(File("../../tests/contract-fixtures/web-backup-restore.json"))
    private val now = Instant.parse(fixture.text("now"))

    private fun read(payload: String) = BackupRestorePlan.read(payload.toByteArray(), now)

    private fun JsonObject.strings(name: String) = getValue(name).jsonArray.map { it.jsonPrimitive.content }

    /** A payload with one long text in it is written as that text's length. */
    private fun JsonObject.payload(): String {
        val filler = get("filler") as? JsonObject ?: return text("payload")
        return text("payload").replace("\"content\":\"\"", "\"content\":\"${filler.text("char").repeat(filler.int("count"))}\"")
    }

    private fun assertPlan(expected: JsonObject, plan: BackupRestorePlan, name: String) {
        assertEquals(expected.list("tags").map { it.text("name") to it.text("color") }, plan.tags.map { it.name to it.color }, name)
        assertEquals(expected.list("notes").size, plan.notes.size, name)
        for ((want, got) in expected.list("notes") zip plan.notes) {
            assertEquals(want.text("title"), got.title, name)
            assertEquals(want.text("content"), got.content, name)
            assertEquals(want.strings("tags"), got.tagKeys, name)
            assertEquals(want.flag("pinned"), got.pinned, name)
            assertEquals(want.text("createdAt"), WebJson.timestamp(got.createdAt), name)
            assertEquals(want.text("updatedAt"), WebJson.timestamp(got.updatedAt), name)
        }
    }

    @Test
    fun `an export that is not UTF-8 is refused, as on the web`() {
        val payload = """{"version":2,"notes":[{"title":"#","content":""}]}""".toByteArray()
        payload[payload.indexOf('#'.code.toByte())] = -1
        assertEquals("Invalid JSON format", assertFailsWith<BackupRefusedException> { BackupRestorePlan.read(payload, now) }.message)
    }

    @Test
    fun `every file the web refuses is refused in its words`() {
        val refused = fixture.list("refused")
        assertTrue(refused.size >= 20)
        for (case in refused) {
            val error = assertFailsWith<BackupRefusedException>(case.text("name")) {
                // The web's importer wrote into an account with no tags.
                BackupRestorePlan.matchTags(read(case.payload()).tags, emptyList())
            }
            assertEquals(case.text("message"), error.message, case.text("name"))
            // The web gives no reason for a file it refuses as late as a write. This says it.
            if (case.text("stage") == "parse") assertEquals("Nothing was restored. ${case.text("shown")}", BackupCopy.refused(error), case.text("name"))
        }
    }

    @Test
    fun `a file with elements a hundred thousand deep is refused or read, and never crashes`() {
        val deep = "<div>".repeat(100_000)
        val plan = runCatching { read("""{"version":2,"notes":[{"title":"Deep","content":"$deep"}]}""") }
        assertTrue(plan.isSuccess || plan.exceptionOrNull() is BackupRefusedException)
        assertFailsWith<BackupRefusedException> { read("[".repeat(100_000)) }
    }

    @Test
    fun `scripts, handlers and unsafe addresses do not come in`() {
        val html = "<p onclick='x()' class='y'>Safe<script>x()</script><img src=x onerror=x()></p><a href='javascript:x()'>link</a><iframe src='https://example.test'>z</iframe>"
        val note = read("""{"version":2,"notes":[{"title":"<b>Title</b> & more","content":"$html"}]}""").notes.single()
        assertEquals("<p>Safe</p><a>link</a>", note.content)
        // A title is text, and stays as it was typed.
        assertEquals("<b>Title</b> & more", note.title)
    }

    @Test
    fun `half an emoji becomes one that every device can read`() {
        val plan = read("""{"version":2,"notes":[{"title":"a\ud83d","content":"<p>\udd11</p>","tags":["1234567890123456789\ud83d\udd11"]}],"tags":[{"name":"1234567890123456789\ud83d\udd11"}]}""")
        val note = plan.notes.single()
        assertEquals("a\uFFFD" to "<p>\uFFFD</p>", note.title to note.content)
        // The cut at 20 goes through the emoji, and the note keeps its tag.
        assertEquals("1234567890123456789\uFFFD", plan.tags.single().name)
        assertEquals(plan.tags.map { it.key }, note.tagKeys)
    }

    @Test
    fun `a tag is matched in any letter case, and a new one whose name is taken refuses the file`() {
        fun tag(key: String) = BackupRestorePlan.Tag(key, key.trim(), "stone")
        assertEquals(listOf(1, 1, null), BackupRestorePlan.matchTags(listOf(tag("Work"), tag("WORK"), tag("New")), listOf("Home", "work")))
        assertFailsWith<BackupRefusedException> { BackupRestorePlan.matchTags(listOf(tag("New"), tag("new")), emptyList()) }
        // Cut to 20, it ends in a space: it matches nothing, and trimmed its name is taken.
        assertFailsWith<BackupRefusedException> { BackupRestorePlan.matchTags(listOf(tag("work ")), listOf("work")) }
        // One is composed and the other not. To JavaScript they are two names.
        assertEquals(listOf<Int?>(null), BackupRestorePlan.matchTags(listOf(tag("caf\u00E9")), listOf("cafe\u0301")))
    }

    @Test
    fun `every file the web takes gives the same notes and tags`() {
        for (case in fixture.list("accepted")) {
            val plan = read(case.text("payload"))
            if ("notes" in case) assertPlan(case, plan, case.text("name")) else assertEquals(case.int("noteCount"), plan.notes.size)
        }
    }

    @Test
    fun `a backup the web made opens and reads as the web reads it`() = runBlocking {
        val backup = fixture.obj("backup")
        val file = backup.text("fileText").toByteArray()
        assertEquals(now, EncryptedBackup.check(file))
        assertPlan(backup, BackupRestorePlan.read(EncryptedBackup(testEngine).open(file, backup.text("passphrase").toCharArray()), now), "backup")
    }

    @Test
    fun `the limits are the web's`() {
        assertEquals(fixture.obj("limits").int("maxFileBytes"), BackupRestorePlan.MAX_FILE_BYTES)
    }

    @Test
    fun `a date reads as JavaScript reads it, and one that is missing or still to come is now`() {
        val kolkata = ZoneId.of("Asia/Kolkata")
        fun parse(text: String) = ImportedDate.parse(text, kolkata)?.toString()
        assertEquals("2026-11-01T00:00:00Z", parse("2026-11-01"))
        assertEquals("2026-01-01T00:00:00Z", parse("2026"))
        assertEquals("2026-11-01T02:30:00Z", parse("2026-11-01T08:00"))
        assertEquals("2026-11-01T08:00:00.123Z", parse("2026-11-01T08:00:00.123987Z"))
        assertEquals("2026-11-01T08:00:00.100Z", parse("2026-11-01T08:00:00.1Z"))
        assertEquals("2026-11-02T00:00:00Z", parse("2026-11-01T24:00:00Z"))
        assertEquals("2026-11-02T07:59:00Z", parse("2026-11-01T08:00:00-23:59"))
        for (bad in listOf("", "yesterday", "2026-13-01", "2026-02-30", "2026-11-01T25:00Z", "2026-11-01T24:01Z", "2026-11-01T08", "2026-11-01+05:30", "-000000", "+300000-01-01", "2026-11-01T08:00:00+24:00")) {
            assertNull(parse(bad), bad)
        }
        val notes = read("""{"version":2,"notes":[{"title":"","content":""},{"title":"","content":"","createdAt":"2099-01-01"},{"title":"","content":"","createdAt":"2026-01-02","updatedAt":"2026-01-01"}]}""").notes
        assertEquals(listOf(now, now, Instant.parse("2026-01-02T00:00:00Z")), notes.map { it.createdAt })
        assertEquals(notes.map { it.createdAt }, notes.map { it.updatedAt })
        assertEquals(listOf(false, false, true), notes.map { it.hasDate })
    }

    @Test
    fun `a note is encrypted under a new id for this account, and nothing is made after a lock or a stop`() {
        val plan = read("""{"version":2,"notes":[{"title":"Secret title","content":"<p>x</p>"},{"title":"Secret title","content":"<p>x</p>"}]}""")
        val held = HeldKeys(migrated.master(), migrated.userId)
        val notes = PreparedRestore.prepare(plan, held).notes
        assertEquals(2, notes.map { it.id }.toSet().size)
        for (note in notes) {
            assertEquals("Secret title", NoteCipher.decrypt(note.encrypted.ciphertext, note.encrypted.iv, note.id, held.userId, held.keys).title)
            assertEquals(NoteCipher.contentHash("Secret title", "<p>x</p>", held.keys), note.encrypted.contentHash)
        }
        assertFalse("Secret" in plan.notes.first().toString())
        assertFailsWith<CancellationException> { PreparedRestore.prepare(plan, held) { throw CancellationException() } }
        assertFailsWith<CancellationException> { BackupRestorePlan.read("""{"version":2,"notes":[{"title":"","content":""}]}""".toByteArray(), now) { throw CancellationException() } }
        held.keys.wipe()
        assertFailsWith<KeyWipedException> { PreparedRestore.prepare(plan, held) }
    }
}
