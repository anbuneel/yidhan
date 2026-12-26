package com.yidhan.store.sync

import com.yidhan.core.store.SAVED_AT
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.ownUser
import com.yidhan.core.store.stranger
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SyncFailure
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.LocalStoreException.Reason
import com.yidhan.store.QueueEntry
import com.yidhan.store.QueueOperation
import com.yidhan.store.QueueOperation.ADD_TAG
import com.yidhan.store.QueueOperation.CREATE
import com.yidhan.store.QueueOperation.DELETE
import com.yidhan.store.QueueOperation.PIN
import com.yidhan.store.QueueOperation.REMOVE_TAG
import com.yidhan.store.QueueOperation.RESTORE
import com.yidhan.store.QueueOperation.SOFT_DELETE
import com.yidhan.store.QueueOperation.UPDATE
import com.yidhan.store.QueueStatus
import com.yidhan.store.column
import com.yidhan.store.database
import com.yidhan.store.jvmDriver
import com.yidhan.store.run
import com.yidhan.store.storeSynced
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlinx.serialization.json.JsonObject

/** The queue in `src/services/offlineNotes.ts`. The web's test names are kept where the case is the same. */
class SyncQueueTest {
    private val driver = jvmDriver()
    private val store = database(driver)
    private val operations get() = store.queueEntries().map { it.operation }

    private fun change(entry: QueueEntry, set: String) = driver.run("UPDATE syncQueue SET $set WHERE id = ${entry.id}")
    private fun block(entry: QueueEntry) = change(entry, "status = 'blocked', retryCount = 5, blockedAt = 1, lastAttemptAt = 1, lastError = 'x'")
    private fun age(entry: QueueEntry, hours: Int, retries: Int) =
        change(entry, "createdAt = ${SAVED_AT - hours * HOUR}, retryCount = $retries")
    private fun one(entry: QueueEntry) = store.queueEntries().single { it.id == entry.id }

    // Where it must not write

    /** Every write in this file and the editor's save. */
    private fun LocalNoteDatabase.everyWrite(entry: QueueEntry): List<() -> Unit> = listOf(
        { apply(fakeWrite("t", "<p>x</p>", noteTwo, userId = userId, isNew = true)) },
        { tagCreate(tagId(9)) },
        { blockStaleEntries(SAVED_AT) },
        { retryBlockedEntries(SAVED_AT) },
        { record(SendOutcome.Processed, entry, SAVED_AT) },
        { record(SendOutcome.Conflict, entry, SAVED_AT) },
        { record(failed(500), entry, SAVED_AT) },
    )

    private fun assertRefused(reason: Reason, open: LocalNoteDatabase, refusing: LocalNoteDatabase) {
        age(open.pin(noteOne), hours = 48, retries = 3)
        block(open.pin(noteTwo))
        val before = open.queueEntries()
        for (write in refusing.everyWrite(before[0])) assertEquals(reason, assertFailsWith<LocalStoreException> { write() }.reason)
        assertEquals(before, open.queueEntries())
        assertEquals(null, open.note(noteTwo))
    }

    @Test
    fun `a database that is behind stops every write, and no answer stops none`() {
        val gate = SchemaGate(SchemaCompatibility.DatabaseBehind(0, 1))
        val behind = database(driver, gate = gate)
        assertRefused(Reason.DATABASE_BEHIND, store, behind)
        gate.compatibility = SchemaCompatibility.Unknown
        behind.everyWrite(behind.queueEntries()[0]).forEach { it() }
    }

    @Test
    fun `an account that may not edit writes nothing to the queue`() {
        val open = database(driver, stranger, TestAccountSetting(stranger))
        assertRefused(Reason.EDITING_NOT_ALLOWED, open, database(driver, stranger, TestAccountSetting(ownUser)))
    }

    @Test
    fun `a change that does not fit its entity is refused`() {
        for ((operation, entity) in listOf(
            ADD_TAG to QueuedEntity.Note(noteOne),
            PIN to QueuedEntity.Tag(tagId(1)),
            CREATE to QueuedEntity.NoteTag(noteOne, tagId(1)),
        )) {
            assertFailsWith<IllegalArgumentException> { store.enqueue(operation, entity, JsonObject(emptyMap()), SAVED_AT) }
        }
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `a newer change never removes a create, or another entity's changes`() {
        store.apply(fakeWrite("t", "<p>x</p>", isNew = true))
        block(store.queueEntries().single())
        store.tagCreate(tagId(1))
        store.pin(noteTwo)
        store.addTag(noteOne, tagId(1))
        store.queued(DELETE, QueuedEntity.Note(noteOne))
        store.queued(DELETE, QueuedEntity.Tag(tagId(1)))
        assertEquals(listOf(CREATE, CREATE, PIN, ADD_TAG, DELETE, DELETE), operations)
    }

    // What a newer change replaces

    @Test
    fun `replaces what the web replaces, blocked or not`() {
        val note = QueuedEntity.Note(noteOne)
        val link = QueuedEntity.NoteTag(noteOne, tagId(1))
        for ((earlier, later, left) in listOf(
            Triple(listOf(PIN), PIN, listOf(PIN)),
            Triple(listOf(SOFT_DELETE), RESTORE, listOf(RESTORE)),
            Triple(listOf(RESTORE), SOFT_DELETE, listOf(SOFT_DELETE)),
            Triple(listOf(SOFT_DELETE), PIN, listOf(SOFT_DELETE, PIN)),
            Triple(listOf(PIN), RESTORE, listOf(PIN, RESTORE)),
            Triple(listOf(PIN, SOFT_DELETE), DELETE, listOf(DELETE)),
            Triple(listOf(ADD_TAG), REMOVE_TAG, listOf(REMOVE_TAG)),
            Triple(listOf(REMOVE_TAG), ADD_TAG, listOf(ADD_TAG)),
        )) {
            for (blocked in listOf(false, true)) {
                driver.run("DELETE FROM syncQueue")
                for (operation in earlier) store.queued(operation, if (operation in link.operations) link else note).let { if (blocked) block(it) }
                store.queued(later, if (later in link.operations) link else note)
                assertEquals(left, operations, "$earlier, then $later")
            }
        }
    }

    // What to send, and in what order

    @Test
    fun `should return entries in dependency order (creates first)`() {
        store.addTag(noteOne, tagId(1))
        store.pin(noteTwo)
        // The phone's clock went back. The order they were queued in decides.
        store.apply(fakeWrite("t", "<p>x</p>", isNew = true, at = 5))
        store.tagCreate(tagId(1), at = 1)
        store.fade(noteTwo)
        assertEquals(listOf(CREATE, CREATE, PIN, SOFT_DELETE, ADD_TAG), store.waitingEntries().map { it.operation })
        assertEquals(listOf("$noteOne", "${tagId(1)}"), store.waitingEntries().take(2).map { it.entityId })
    }

    @Test
    fun `should exclude blocked entries from automatic processing`() {
        val waits = store.pin(noteOne)
        val blocked = store.pin(noteTwo).also(::block)
        assertEquals(listOf(waits.id), store.waitingEntries().map { it.id })
        assertEquals(null, store.waitingEntry(blocked.id))
        assertEquals(QueueCounts(pending = 1, blocked = 1, blockedError = store.queueEntries().last().lastError), store.queueCounts())
    }

    // Stale changes

    @Test
    fun `should NOT clean up stale create entries (preserves user data)`() {
        store.apply(fakeWrite("t", "<p>x</p>", isNew = true))
        store.tagCreate()
        for (entry in store.queueEntries()) age(entry, hours = 24 * 365, retries = 5)
        val before = store.queueEntries()
        assertEquals(0, store.blockStaleEntries(SAVED_AT))
        assertEquals(before, store.queueEntries())
    }

    @Test
    fun `should not block retrying entries before the 24-hour stale threshold`() {
        age(store.pin(noteOne), hours = 2, retries = 4)
        age(store.pin(noteTwo), hours = 24, retries = 3)
        age(store.fade(noteTwo), hours = 48, retries = 2)
        val before = store.queueEntries()
        assertEquals(0, store.blockStaleEntries(SAVED_AT))
        assertEquals(before, store.queueEntries())
    }

    @Test
    fun `should block stale non-create entries older than 24 hours`() {
        val stale = store.pin().also { age(it, hours = 48, retries = 3) }
        val before = one(stale)
        assertEquals(1, store.blockStaleEntries(SAVED_AT))
        assertEquals(
            before.copy(status = QueueStatus.BLOCKED, lastError = STALE_MESSAGE, lastAttemptAt = SAVED_AT, blockedAt = SAVED_AT, updatedAt = SAVED_AT),
            one(stale),
        )
    }

    // Retry blocked changes

    @Test
    fun `should reset blocked entries back to pending`() {
        val entry = store.pin()
        block(entry)
        assertEquals(1, store.retryBlockedEntries(SAVED_AT + 1))
        assertEquals(entry.copy(updatedAt = SAVED_AT + 1), one(entry))
        assertEquals(0, store.retryBlockedEntries(SAVED_AT + 1))
    }

    /** One blocked change over a note and a link in each state. Kept when the change still says what the device shows. */
    @Test
    fun `Retry drops a blocked change this device has undone, and no other`() {
        val note = QueuedEntity.Note(noteOne)
        val link = QueuedEntity.NoteTag(noteOne, tagId(1))
        val linked = "INSERT INTO noteTags (noteId, tagId, syncStatus) VALUES ('$noteOne', '${tagId(1)}', 'pending')"
        fun queue(operation: QueueOperation) = { store.queued(operation, if (operation in link.operations) link else note) }
        for ((state, blocked, kept) in listOf(
            Triple("UPDATE notes SET deletedAt = NULL", queue(SOFT_DELETE), false),
            Triple("UPDATE notes SET deletedAt = 5", queue(SOFT_DELETE), true),
            Triple("UPDATE notes SET deletedAt = 5", queue(RESTORE), false),
            Triple("UPDATE notes SET deletedAt = NULL", queue(RESTORE), true),
            Triple("UPDATE notes SET pinned = 0", { store.pin(pinned = true) }, false),
            Triple("UPDATE notes SET pinned = 1", { store.pin(pinned = true) }, true),
            Triple("UPDATE notes SET pinned = 1", { store.pin(pinned = false) }, false),
            Triple("UPDATE notes SET pinned = 0", { store.pin(pinned = false) }, true),
            Triple("DELETE FROM noteTags", queue(ADD_TAG), false),
            Triple(linked, queue(ADD_TAG), true),
            Triple(linked, queue(REMOVE_TAG), false),
            Triple("DELETE FROM noteTags", queue(REMOVE_TAG), true),
            Triple("UPDATE notes SET deletedAt = 5", queue(DELETE), true),
            // No row says nothing about what was undone.
            Triple("DELETE FROM notes", queue(SOFT_DELETE), true),
            Triple("DELETE FROM notes", { store.pin() }, true),
            Triple("DELETE FROM notes", { store.tagCreate() }, true),
        )) {
            for (table in listOf("notes", "noteTags", "syncQueue")) driver.run("DELETE FROM $table")
            driver.storeSynced("t", "<p>x</p>")
            driver.run(state)
            val entry = blocked()
            // One like it that is not blocked stays, whatever the note says.
            assertEquals(0, store.retryBlockedEntries(SAVED_AT))
            assertEquals(1, store.queueEntries().size)
            block(entry)
            assertEquals(1, store.retryBlockedEntries(SAVED_AT))
            assertEquals(if (kept) 1 else 0, store.queueEntries().size, "$state, then ${entry.operation}")
        }
    }

    // What a send came to

    @Test
    fun `an outcome for an entry that has been replaced changes nothing`() {
        val old = store.pin(pinned = true)
        val newer = store.pin(pinned = false)
        for (outcome in listOf(SendOutcome.Processed, SendOutcome.Conflict, failed(503), failed(400), SendOutcome.Failed(SyncFailure.noAnswer()))) {
            store.record(outcome, old, SAVED_AT + 1)
            assertEquals(listOf(newer), store.queueEntries())
        }
    }

    @Test
    fun `a sent tag link is marked synced, unless a newer change to it waits`() {
        fun linkStatus() = driver.column("SELECT syncStatus FROM noteTags").single()
        driver.run("INSERT INTO noteTags (noteId, tagId, syncStatus) VALUES ('$noteOne', '${tagId(1)}', 'pending')")
        val first = store.addTag()
        // Taken off and put back while the first add was on its way.
        store.queued(REMOVE_TAG, QueuedEntity.NoteTag(noteOne, tagId(1)))
        val second = store.addTag()
        store.record(SendOutcome.Processed, first, SAVED_AT)
        assertEquals("pending", linkStatus())
        store.record(failed(503), second, SAVED_AT)
        assertEquals("pending", linkStatus())
        // The server had the link already.
        assertEquals(Recorded.Sent, store.record(failed(409, "23505"), second, SAVED_AT))
        assertEquals("synced", linkStatus())
        assertEquals(emptyList(), store.queueEntries())
    }
}
