package com.yidhan.store

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryBuilder
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.store.stranger
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.sync.BASE
import com.yidhan.store.sync.HERE
import com.yidhan.store.sync.THERE
import com.yidhan.store.sync.TwoDevices
import com.yidhan.store.sync.tagId
import com.yidhan.store.sync.value
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonPrimitive

/** The open note's save, and the library read from this device (`SyncSessionStore.swift`). Where a conflict must not come first. */
class OpenNotesTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private fun hash(html: String, id: LowercaseUuid = noteOne) = fakeWrite("t", html, id).encrypted.contentHash
    private fun save(html: String, basedOn: String?, isNew: Boolean = false) = store.saveOver(fakeWrite("t", html, isNew = isNew, at = devices.now()), basedOn)

    // The save

    @Test
    fun `words over the version that is here are a plain save`() = runTest {
        devices.synced()
        save(HERE, basedOn = hash(BASE))
        assertEquals(SyncStatus.PENDING, devices.local.syncStatus)
        assertNull(store.conflict(noteOne))
        // Its own unsent words are no other device's.
        save(THERE, basedOn = hash(HERE))
        assertNull(store.conflict(noteOne))
        assertEquals(1, devices.sync().processed)
        assertEquals(THERE, devices.serverText)
    }

    @Test
    fun `a pin, a fade or the very same words from another device are no conflict`() = runTest {
        devices.synced()
        devices.otherDeviceSets("pinned", JsonPrimitive(true))
        devices.otherDeviceSets("deleted_at", JsonPrimitive("2026-12-20T00:00:00+00:00"))
        devices.pull()
        save(HERE, basedOn = hash(BASE))
        assertNull(store.conflict(noteOne))

        devices.sync()
        devices.otherDeviceWrites(THERE)
        devices.pull()
        save(THERE, basedOn = hash(HERE))
        assertNull(store.conflict(noteOne))
        assertEquals(THERE, devices.localText)
    }

    @Test
    fun `a new note is made once, and nothing is written for a stranger or a database that is behind`() {
        save(HERE, basedOn = null, isNew = true)
        assertNull(store.conflict(noteOne))
        assertEquals(listOf(QueueOperation.CREATE), store.queueEntries().map { it.operation })

        assertFailsWith<LocalStoreException> { store.saveOver(fakeWrite("t", HERE, userId = stranger, isNew = true), null) }
        val gate = SchemaGate(SchemaCompatibility.DatabaseBehind(0, 1))
        val behind = database(gate = gate)
        assertFailsWith<LocalStoreException> { behind.saveOver(fakeWrite("t", HERE, isNew = true), null) }
        assertEquals(emptyList(), behind.libraryRows().notes)
    }

    @Test
    fun `another device's words that came in under the editor are kept beside these`() = runTest {
        devices.synced()
        devices.otherDeviceWrites(THERE)
        devices.pull()
        val theirs = devices.row
        save(HERE, basedOn = hash(BASE))
        assertEquals(SyncStatus.CONFLICT, devices.local.syncStatus)
        assertEquals(HERE, devices.localText)
        val kept = assertNotNull(store.conflict(noteOne))
        assertEquals(theirs.value("encrypted_payload"), kept.serverEncryptedPayload)
        assertEquals(theirs.value("updated_at"), kept.serverUpdatedAtRaw)
        // The send holds these words back, and the server keeps the others.
        assertEquals(1, devices.sync().conflicts)
        assertEquals(THERE, devices.serverText)
        // More words go to this side of it.
        save("<p>more</p>", basedOn = hash(HERE))
        assertEquals("<p>more</p>", devices.localText)
        assertEquals(kept.serverContentHash, store.conflict(noteOne)?.serverContentHash)
        assertEquals(SyncStatus.CONFLICT, devices.local.syncStatus)
    }

    @Test
    fun `words that came in while a pin waits are kept too`() = runTest {
        devices.synced()
        devices.otherDeviceWrites(THERE)
        devices.pull()
        // The pin makes the row wait, with the other device's words in it.
        store.setPinned(noteOne, true, devices.now())
        assertEquals(SyncStatus.PENDING, devices.local.syncStatus)
        save(HERE, basedOn = hash(BASE))
        assertEquals(hash(THERE), store.conflict(noteOne)?.serverContentHash)
    }

    @Test
    fun `a note another device deleted comes back with these words, in conflict, and is not sent`() = runTest {
        devices.synced()
        devices.server.remove(noteOne)
        devices.pull()
        assertEquals(NoteStanding.Gone, store.standing(noteOne, hash(BASE)))
        save(HERE, basedOn = hash(BASE))
        assertEquals(HERE, devices.localText)
        assertEquals(true, store.conflict(noteOne)?.serverDeleted)
        assertEquals(1, devices.sync().conflicts)
        assertEquals(emptyMap(), devices.server.notes)
        assertEquals(NoteStanding.InConflict, store.standing(noteOne, hash(HERE)))
    }

    // How the note stands

    @Test
    fun `confirmed is said only for words the server has answered for`() = runTest {
        devices.create()
        assertEquals(NoteStanding.Current(isConfirmed = false), store.standing(noteOne, hash(BASE)))
        devices.sync()
        assertEquals(NoteStanding.Current(isConfirmed = true), store.standing(noteOne, hash(BASE)))
        save(HERE, basedOn = hash(BASE))
        assertEquals(NoteStanding.Current(isConfirmed = false), store.standing(noteOne, hash(HERE)))
        devices.sync()
        assertEquals(NoteStanding.Current(isConfirmed = true), store.standing(noteOne, hash(HERE)))
        devices.otherDeviceWrites(THERE)
        devices.pull()
        assertEquals(THERE, assertIs<NoteStanding.Newer>(store.standing(noteOne, hash(HERE))).row.fields.opened().content)
        store.moveToTrash(noteOne, devices.now())
        assertEquals(NoteStanding.InTrash, store.standing(noteOne, hash(THERE)))
    }

    // The library

    @Test
    fun `the library has this device's words, sent or not, with their tags, and no trash`() = runTest {
        devices.synced()
        devices.otherDeviceMakes(THERE, noteTwo)
        devices.otherDeviceSetsTag(tagId(1), "Work", "terracotta")
        devices.otherDeviceLinks(noteOne, tagId(1))
        devices.pull()
        save(HERE, basedOn = hash(BASE))
        store.setPinned(noteOne, true, devices.now())

        fun library(only: LowercaseUuid? = null) = LibraryBuilder.build(store.libraryRows(only), fakeKey(), ownUser)
        val note = library().single { it.id == noteOne }
        assertEquals(HERE, note.opened?.text?.content)
        assertEquals(listOf("Work"), note.tags.map { it.name })
        assertEquals(true, note.pinned)
        assertEquals(devices.local.updatedAt, note.editedAt?.toEpochMilli())
        assertEquals(devices.local.createdAt, note.createdAt?.toEpochMilli())
        assertEquals(listOf(note), library(noteOne))
        assertEquals(setOf(noteOne, noteTwo), library().map { it.id }.toSet())

        store.moveToTrash(noteOne, devices.now())
        assertEquals(listOf(noteTwo), library().map { it.id })
        assertEquals(emptyList(), library(noteOne))
        assertEquals(LibraryTime.parse(store.note(noteTwo)!!.serverUpdatedAtRaw), LibraryTime.parse(store.libraryRows(noteTwo).notes.single().updatedAt))
    }
}
