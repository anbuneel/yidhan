package com.yidhan.store

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.FakeDraft
import com.yidhan.core.store.NoteAutosaver
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.SAVED_AT
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.store.stranger
import com.yidhan.store.LocalStoreException.Reason
import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject

/** The tables on the JVM driver. Where they must not take a write comes first. */
class LocalNoteDatabaseTest {
    private val driver = jvmDriver()
    private val store = database(driver)
    private val row get() = assertNotNull(store.note(noteOne))
    private val operations get() = store.queueEntries().map { it.operation }

    private fun assertEmpty(database: LocalNoteDatabase = store) {
        assertNull(database.note(noteOne))
        assertTrue(database.queueEntries().isEmpty())
    }

    private fun refusal(body: () -> Unit) = assertFailsWith<LocalStoreException>(block = body).reason

    // Where it must not write

    @Test
    fun `a real account writes nothing, even through a store that got opened`() {
        for (setting in listOf(testAccount, TestAccountSetting(null))) {
            val theirs = database(jvmDriver(), stranger, setting)
            assertEquals(Reason.EDITING_NOT_ALLOWED, refusal { theirs.apply(fakeWrite("t", "<p>x</p>", userId = stranger, isNew = true)) })
            assertEmpty(theirs)
        }
    }

    @Test
    fun `a write for another user is refused`() {
        assertEquals(Reason.WRONG_USER, refusal { store.apply(fakeWrite("t", "<p>x</p>", userId = stranger, isNew = true)) })
        assertEmpty()
    }

    @Test
    fun `an update to a note with no row is refused`() {
        assertEquals(Reason.NOTE_MISSING, refusal { store.apply(fakeWrite("t", "<p>x</p>")) })
        assertEmpty()
    }

    @Test
    fun `a failure between the row and the queue leaves neither`() {
        store.betweenRowAndQueue = { throw IllegalStateException("fake disk full") }
        assertFailsWith<IllegalStateException> { store.apply(fakeWrite("t", "<p>x</p>", isNew = true)) }
        assertEmpty()

        driver.storeSynced("Old", "<p>old</p>")
        val before = row
        assertFailsWith<IllegalStateException> { store.apply(fakeWrite("New", "<p>new</p>")) }
        assertEquals(before, row)
        assertTrue(store.queueEntries().isEmpty())
    }

    @Test
    fun `a locked or read-only note gives nothing to save`() {
        driver.storeSynced("", "<ul data-type=\"taskList\"><li><p>x</p></li></ul>")
        assertIs<NoteForEditing.Opening.ReadOnly>(NoteForEditing.open(row.fields, noteOne, HeldKeys(fakeKey(), ownUser)))
        assertEquals(NoteForEditing.Opening.Locked, NoteForEditing.open(row.fields, noteOne, HeldKeys(fakeKey(9), ownUser)))
    }

    @Test
    fun `the tables refuse plaintext, empty ciphertext and an uppercase id`() {
        fun note(id: String = "$noteOne", payload: String = "c") =
            "INSERT INTO notes (id, userId, createdAt, updatedAt, syncStatus, localUpdatedAt, encryptedPayload, encryptionIv, encryptionVersion, contentHash) " +
                "VALUES ('$id', '$ownUser', 1, 1, 'pending', 1, '$payload', 'iv', 1, 'h')"
        fun entry(payload: String, operation: String = "update") =
            "INSERT INTO syncQueue (clientMutationId, operation, entityType, entityId, payload, createdAt, updatedAt) " +
                "VALUES ('${payload.hashCode()}', '$operation', 'note', '$noteOne', '$payload', 1, 1)"

        for (bad in listOf(
            note(payload = ""),
            note(id = "$noteOne".uppercase()),
            entry("""{"title":"plain","content":"","encrypted_payload":"c"}"""),
            entry("""{"title":"","content":"<p>plain</p>","encrypted_payload":"c"}"""),
            entry("""{"title":"","content":""}""", "create"),
            entry("""{"title":"","content":"","encrypted_payload":""}""", "create"),
        )) {
            assertFailsWith<java.sql.SQLException>(bad) { driver.run(bad) }
        }
        assertEmpty()
        // The same statements with nothing wrong in them.
        driver.run(note())
        driver.run(entry("""{"title":"","content":"","encrypted_payload":"c"}"""))
        driver.run(entry("""{"pinned":true}""", "pin"))
    }

    @Test
    fun `no table has a column for a title or content`() {
        val tables = driver.column("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
        assertEquals(listOf("hydration", "noteConflicts", "noteTags", "notes", "pullCursors", "syncQueue", "tags"), tables)
        for (table in tables) {
            val columns = driver.column("PRAGMA table_info($table)", index = 1).map { it!!.lowercase() }
            assertTrue(columns.none { it == "title" || it == "content" || it == "body" }, "$table: $columns")
        }
    }

    /** The iPhone's tables, read from its migrations, so the two cannot drift apart unseen. */
    @Test
    fun `the tables have the iPhone's columns, and two of the web's`() {
        val swift = File("../../ios/YidhanCore/Sources/YidhanStore/StoreSchema.swift").readText()
        val create = Regex("""CREATE TABLE (\w+) \(\n(.*?)\n\s*\) STRICT;""", RegexOption.DOT_MATCHES_ALL)
        val added = Regex("""ALTER TABLE (\w+) ADD COLUMN (\w+)""")
        val expected = mutableMapOf<String, MutableSet<String>>()
        for (match in create.findAll(swift)) {
            val indent = Regex("^ *").find(match.groupValues[2])!!.value
            val columns = Regex("^$indent([a-z]\\w*) ", RegexOption.MULTILINE).findAll(match.groupValues[2]).map { it.groupValues[1] }
            expected[match.groupValues[1].removeSuffix("_new")] = columns.toMutableSet()
        }
        for (match in added.findAll(swift)) expected.getValue(match.groupValues[1]) += match.groupValues[2]
        assertEquals(7, expected.size)
        // The web's, which the iPhone does not have yet.
        expected.getValue("notes") += "sentContentHash"
        expected.getValue("noteConflicts") += "dismissed"
        for ((table, columns) in expected) {
            assertEquals(columns, driver.column("PRAGMA table_info($table)", index = 1).mapTo(mutableSetOf()) { it!! }, table)
        }
    }

    @Test
    fun `no saved word is in any file`() {
        val directory = Files.createTempDirectory("yidhan-store").toFile()
        try {
            val file = File(directory, "notes.sqlite")
            val onDisk = jvmDriver(file)
            onDisk.storeSynced("canary-title", "<p>canary-start</p>")
            val database = database(onDisk)
            val held = HeldKeys(fakeKey(), ownUser)
            val note = assertIs<NoteForEditing.Opening.Editable>(NoteForEditing.open(database.note(noteOne)!!.fields, noteOne, held)).note
            val draft = FakeDraft(note)
            val saver = NoteAutosaver(note, draft, database, { held }, CoroutineScope(Dispatchers.Unconfined))
            draft.compose("<p>canary-start canary-typed</p>")
            assertTrue(saver.close())
            assertEquals("<p>canary-start canary-typed</p>", database.note(noteOne)!!.fields.opened().content)
            // Read while it is open, with whatever journal there is.
            val files = directory.walk().filter { it.isFile }.toList()
            assertTrue(files.isNotEmpty())
            for (each in files) {
                val bytes = each.readBytes()
                assertFalse("canary" in String(bytes, Charsets.ISO_8859_1), each.name)
                // UTF-16 in either order, whichever byte it starts at.
                assertFalse("canary" in String(bytes.filter { it != 0.toByte() }.toByteArray(), Charsets.ISO_8859_1), each.name)
            }
            database.close()
        } finally {
            directory.deleteRecursively()
        }
    }

    // What it writes

    @Test
    fun `a new note gets a pending row and one create`() {
        val write = fakeWrite("Title", "<p>body</p>", isNew = true)
        store.apply(write)
        assertEquals(
            StoredNoteRow(
                id = "$noteOne", userId = "$ownUser", pinned = false, deletedAt = null,
                createdAt = SAVED_AT, updatedAt = SAVED_AT, syncStatus = SyncStatus.PENDING,
                lastSyncedAt = null, serverUpdatedAt = null, localUpdatedAt = SAVED_AT,
                encryptedPayload = write.encrypted.ciphertext, encryptionIv = write.encrypted.iv, encryptionVersion = 1,
                contentHash = write.encrypted.contentHash, confirmedContentHash = null, serverUpdatedAtRaw = null, sentContentHash = null,
            ),
            row,
        )
        val entry = store.queueEntries().single()
        assertNotNull(LowercaseUuid.parse(entry.clientMutationId))
        assertEquals(
            QueueEntry(
                entry.id, entry.clientMutationId, QueueOperation.CREATE, QueueEntityType.NOTE, "$noteOne", entry.payload, SAVED_AT,
                retryCount = 0, QueueStatus.PENDING, lastError = null, lastAttemptAt = null, blockedAt = null, updatedAt = SAVED_AT,
            ),
            entry,
        )
    }

    @Test
    fun `an update keeps what it does not own`() {
        driver.storeSynced("Old", "<p>a</p>")
        val before = row
        val write = fakeWrite("Old", "<p>ab</p>", at = 5000)
        store.apply(write)
        val expected = before.copy(
            updatedAt = 5000, localUpdatedAt = 5000, syncStatus = SyncStatus.PENDING,
            encryptedPayload = write.encrypted.ciphertext, encryptionIv = write.encrypted.iv, contentHash = write.encrypted.contentHash,
        )
        assertEquals(expected, row)
        assertEquals(listOf(QueueOperation.UPDATE), operations)
        assertFalse("pinned" in Json.parseToJsonElement(store.queueEntries().single().payload).jsonObject)
    }

    @Test
    fun `a note in conflict stays in conflict`() {
        driver.storeSynced("Old", "<p>a</p>")
        driver.run("UPDATE notes SET syncStatus = 'conflict'")
        store.apply(fakeWrite("Old", "<p>ab</p>"))
        assertEquals(SyncStatus.CONFLICT, row.syncStatus)
    }

    @Test
    fun `later edits leave one update, and the create stays`() {
        store.apply(fakeWrite("", "<p>1</p>", isNew = true))
        store.apply(fakeWrite("", "<p>other</p>", noteTwo, isNew = true))
        store.apply(fakeWrite("", "<p>other 2</p>", noteTwo))
        store.apply(fakeWrite("", "<p>12</p>"))
        // Blocked by an earlier send. The web drops it too.
        driver.run("UPDATE syncQueue SET status = 'blocked', blockedAt = 1 WHERE operation = 'update' AND entityId = '$noteOne'")
        // The phone's clock went back, and the order stays.
        store.apply(fakeWrite("", "<p>123</p>", at = 1))

        val entries = store.queueEntries()
        assertEquals(
            listOf(noteOne to QueueOperation.CREATE, noteTwo to QueueOperation.CREATE, noteTwo to QueueOperation.UPDATE, noteOne to QueueOperation.UPDATE)
                .map { (id, operation) -> id.value to operation },
            entries.map { it.entityId to it.operation },
        )
        assertEquals(QueueStatus.PENDING, entries.last().status)
        assertEquals(NoteText("", "<p>123</p>"), row.fields.opened())
        assertContentEquals(entries.map { it.id }.sorted(), entries.map { it.id })
    }
}
