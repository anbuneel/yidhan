package com.yidhan.store

import com.yidhan.core.backup.BackupRefusedException
import com.yidhan.core.backup.BackupRestorePlan
import com.yidhan.core.backup.PreparedRestore
import com.yidhan.core.crypto.uuid
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals

/** The write of a restore. What it leaves alone, and when it writes nothing, comes first. */
class BackupRestoreStoreTest {
    private val driver = jvmDriver()
    private val gate = SchemaGate()
    private val store = database(driver, gate = gate)
    private val held = HeldKeys(fakeKey(), ownUser)
    private val otherUser = uuid("0a0b0c0d-1111-4222-8333-0000000167a7")
    private val restoredAt = Instant.parse("2026-12-26T09:00:00Z")

    private fun note(title: String, created: String? = "2026-03-01T08:00:00.123Z", tags: String = "", pinned: Boolean = false) =
        """{"title":"$title","content":"<p>x</p>","pinned":$pinned,"tags":[$tags]${created?.let { ""","createdAt":"$it","updatedAt":"2026-04-01T08:00:00.456Z"""" }.orEmpty()}}"""

    private fun prepared(vararg notes: String, tags: String = "", held: HeldKeys = this.held, at: Instant = restoredAt) =
        PreparedRestore.prepare(BackupRestorePlan.read("""{"version":2,"notes":[${notes.joinToString()}],"tags":[$tags]}""".toByteArray(), at), held)

    private fun restore(restore: PreparedRestore, at: Instant = restoredAt) = store.restoreBackup(restore, store.sameNotes(restore, held), at.toEpochMilli())

    private fun titles() = driver.column("SELECT id FROM notes ORDER BY rowid").map { id ->
        val row = store.tables.notesQueries.byId(id!!).executeAsOne()
        row.fields.opened(uuid(id)).title
    }

    /** Runs [write], which must write nothing. */
    private inline fun <reified E : Throwable> refuses(crossinline write: () -> Unit): E {
        val before = driver.everything()
        val error = assertFailsWith<E> { write() }
        assertEquals(before, driver.everything())
        return error
    }

    // Where it should not fire

    @Test
    fun `an account that may not edit, another account's restore and a database that is behind write nothing`() {
        val restore = prepared(note("A"))
        val other = database(driver, setting = TestAccountSetting(otherUser))
        assertEquals(LocalStoreException.Reason.EDITING_NOT_ALLOWED, refuses<LocalStoreException> { other.restoreBackup(restore, emptySet(), 1) }.reason)
        val theirs = prepared(note("A"), held = HeldKeys(fakeKey(), otherUser))
        assertEquals(LocalStoreException.Reason.WRONG_USER, refuses<LocalStoreException> { store.restoreBackup(theirs, emptySet(), 1) }.reason)
        gate.compatibility = SchemaCompatibility.DatabaseBehind(0, 1)
        assertEquals(LocalStoreException.Reason.DATABASE_BEHIND, refuses<LocalStoreException> { store.restoreBackup(restore, emptySet(), 1) }.reason)
    }

    @Test
    fun `a restore that may not end takes everything back`() {
        refuses<IllegalStateException> {
            store.restoreBackup(prepared(note("A", tags = "\"New\""), tags = """{"name":"New"}"""), emptySet(), 1) { error("locked") }
        }
    }

    @Test
    fun `a failure after the notes, or a new tag whose name is taken, takes everything back`() {
        store.createTag("work", 1000)
        store.betweenRowAndQueue = { error("disk") }
        refuses<IllegalStateException> { restore(prepared(note("A", tags = "\"New\""), note("B"), tags = """{"name":"New"}""")) }
        store.betweenRowAndQueue = {}
        // Cut to 20 characters it ends in a space, so it is not the tag here, and trimmed it has its name.
        store.createTag("1234567890123456789", 1000)
        refuses<BackupRefusedException> { restore(prepared(note("A"), tags = """{"name":"First"},{"name":"1234567890123456789 x"}""")) }
    }

    @Test
    fun `a newer note, one with unsent words and one in conflict stay as they are, and the restored ones go beside them`() {
        driver.storeSynced("Same", "<p>newer</p>")
        store.apply(fakeWrite("Unsent", "<p>x</p>", noteTwo, isNew = true, at = 2000))
        driver.run("UPDATE notes SET createdAt = ${Instant.parse("2026-03-01T08:00:00.123Z").toEpochMilli()}")
        driver.run("UPDATE notes SET syncStatus = 'conflict' WHERE id = '$noteOne'")
        val before = listOf(store.note(noteOne), store.note(noteTwo)) to store.queueEntries()
        assertEquals(RestoreResult(notes = 1, alreadyHere = 1, newTags = 0), restore(prepared(note("Same"), note("Unsent"))))
        assertEquals(before, listOf(store.note(noteOne), store.note(noteTwo)) to store.queueEntries().take(1))
        assertEquals(listOf("Same", "Unsent", "Same"), titles())
    }

    @Test
    fun `the same file twice adds nothing, whatever its notes have in common`() {
        val notes = arrayOf(note("A"), note("A"), note("A", created = "2026-03-02"), note("A", created = null), note("", created = null))
        assertEquals(5, restore(prepared(*notes)).notes)
        val before = driver.everything()
        val later = restoredAt.plusSeconds(3600)
        assertEquals(RestoreResult(notes = 0, alreadyHere = 5, newTags = 0), restore(prepared(*notes, at = later), later))
        assertEquals(before, driver.everything())
        // One more like it is one more note.
        assertEquals(RestoreResult(notes = 1, alreadyHere = 5, newTags = 0), restore(prepared(*notes, note("A"))))
    }

    @Test
    fun `an equal note that is in the trash, in conflict or locked does not stand in for the restored one`() {
        fun id() = uuid(driver.column("SELECT id FROM notes ORDER BY rowid DESC LIMIT 1").single()!!)
        val file = prepared(note("A"))
        restore(file)
        store.moveToTrash(id(), 5000)
        assertEquals(1, restore(prepared(note("A"))).notes)
        driver.run("UPDATE notes SET syncStatus = 'conflict' WHERE id = '${id()}'")
        assertEquals(1, restore(prepared(note("A"))).notes)
        driver.run("UPDATE notes SET encryptionIv = 'AAAAAAAAAAAAAAAA' WHERE id = '${id()}'")
        assertEquals(1, restore(prepared(note("A"))).notes)
        assertEquals(0, restore(prepared(note("A"))).notes)
    }

    // What it writes

    @Test
    fun `each note is new, keeps its own dates and pin, and goes out after its tags and before its links`() {
        store.createTag("Work", 1000)
        val work = store.tags().single()
        val restore = prepared(note("A", tags = "\"work\",\"Home\",\"work\",\"unknown\"", pinned = true), note("B"), tags = """{"name":"work","color":"plum"},{"name":"Home","color":"sage"}""")
        assertEquals(RestoreResult(notes = 2, alreadyHere = 0, newTags = 1), restore(restore))
        val (first, second) = restore.notes
        val row = store.note(first.id)!!
        assertEquals("A", row.fields.opened(first.id).title)
        assertEquals(listOf("2026-03-01T08:00:00.123Z", "2026-04-01T08:00:00.456Z"), listOf(row.createdAt, row.updatedAt).map { Instant.ofEpochMilli(it).toString() })
        assertEquals(listOf(true, false), listOf(row.pinned, store.note(second.id)!!.pinned))
        assertEquals(SyncStatus.PENDING to null, row.syncStatus to row.confirmedContentHash)
        // The tag that is here keeps its name and colour.
        assertEquals(work, store.tag(uuid(work.id)))
        val home = store.tags().single { it.name == "Home" }
        assertEquals("sage", home.color)
        assertEquals(setOf(work.id, home.id), store.tagLinks(first.id).map { it.tagId }.toSet())
        assertEquals(
            listOf("create ${work.id}", "create ${home.id}", "create ${first.id}", "create ${second.id}", "add_tag ${first.id}:${work.id}", "add_tag ${first.id}:${home.id}"),
            store.queueEntries().map { "${it.operation.stored} ${it.entityId}" },
        )
        assertNotEquals(noteOne, first.id)
        for (words in listOf("<p>", "\"A\"")) assertEquals(emptyList(), driver.everything().values.flatten().filter { words in it.orEmpty() })
    }
}
