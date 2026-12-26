package com.yidhan.core.library

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.search.SearchOutcome
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.Gate
import com.yidhan.core.session.SessionHarness
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.migrated
import com.yidhan.core.session.sessionTest
import com.yidhan.core.session.waysOut
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNotSame
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.currentCoroutineContext

/** The library of an account that may edit, read from this device. Where that must not happen comes first. */
class DeviceLibraryTest {
    private val rows = LibraryRows(migrated)

    /** A device in memory. A sync puts [arriving] on it. */
    private inner class FakeDevice(private val mayEdit: Boolean = true) : DeviceNotes {
        val calls = mutableListOf<String>()
        var here = listOf<ServerNoteRow>()
        var arriving: List<ServerNoteRow>? = null
        var beforeRead: suspend () -> Unit = {}
        var beforeSyncEnds: suspend () -> Unit = {}
        var failure: () -> LibraryFailure? = { null }

        override fun holds(userId: LowercaseUuid) = mayEdit && userId == migrated.userId

        override suspend fun notes(userId: LowercaseUuid): PulledRows {
            calls += "notes"
            return PulledRows(here, tags, links).also { beforeRead() }
        }

        var hasAll = false
        override suspend fun hasAll(userId: LowercaseUuid) = hasAll

        var isRefused = false
        override suspend fun isRefused(userId: LowercaseUuid) = isRefused

        override fun note(id: LowercaseUuid): PulledRows {
            calls += "note"
            return PulledRows(here.filter { it.id == id }, tags, links)
        }

        var tags = listOf<ServerTagRow>()
        var links = listOf<ServerNoteTagRow>()
        override fun tags() = tags.also { calls += "tags" }

        fun tag(number: Int, vararg names: String) {
            links = links + names.map { ServerNoteTagRow(noteId(number).value, it) }
            tags = (tags + names.map { ServerTagRow(it, it) }).distinct()
        }

        override suspend fun sync(userId: LowercaseUuid): LibraryFailure? {
            calls += "sync"
            beforeSyncEnds()
            here = arriving ?: here
            return failure()
        }

        override fun cleared() {
            calls += "cleared"
        }
    }

    private val device = FakeDevice()
    private var serverReads = 0

    private suspend fun SessionHarness.library(device: DeviceNotes = this@DeviceLibraryTest.device) =
        Library(session, { rows.two().also { serverReads++ } }, CoroutineScope(currentCoroutineContext()), device = device)

    private suspend fun SessionHarness.loaded(): Library {
        val library = library()
        unlocked(migrated)
        device.calls.clear()
        library.load().join()
        return library
    }

    private val Library.shown get() = assertIs<LibraryState.Loaded>(state.value)
    private val Library.titles get() = shown.notes.map { it.opened?.text?.title }
    private fun note(number: Int, title: String = "Note $number", minute: Int = 30 - number) =
        rows.note(number, title, updatedAt = "2026-12-13T09:%02d:00+00:00".format(minute))

    // Where it should not fire

    @Test
    fun `an account that may not edit reads the server and never touches this device`() = sessionTest {
        val device = FakeDevice(mayEdit = false)
        val library = library(device)
        unlocked(migrated)
        device.calls.clear()
        library.load().join()
        library.open(noteId(1))
        library.close()
        library.load().join()
        assertEquals(2, serverReads)
        assertEquals(emptyList(), device.calls)
        assertEquals(2, library.shown.notes.size)
    }

    @Test
    fun `a change on this device shows nothing while the vault is locked, or for an account that may not edit`() {
        for ((way, _, leave) in waysOut) sessionTest {
            device.here = listOf(note(1))
            val library = loaded()
            val gate = Gate()
            device.beforeRead = gate::pass
            library.deviceChanged()
            gate.untilArrived()
            leave()
            gate.open()
            library.deviceChanged()
            library.changedHere(noteId(1))
            library.changedHere(null)
            library.toggleFilter("Work")
            library.synced(null, hasChanged = true)
            library.synced(LibraryFailure.UNSAFE_DATA, hasChanged = false)
            settled()
            assertEquals(LibraryState.Idle, library.state.value, way)
            device.beforeRead = {}
        }
        sessionTest {
            val device = FakeDevice(mayEdit = false)
            val library = library(device)
            unlocked(migrated)
            library.load().join()
            device.calls.clear()
            library.deviceChanged()
            library.changedHere(noteId(1))
            library.changedHere(null)
            settled()
            assertEquals(emptyList(), device.calls)
            assertEquals(1, serverReads)
        }
    }

    @Test
    fun `a sync nobody asked for says nothing when it fails, and never brings unsafe notes back`() = sessionTest {
        device.here = listOf(note(1))
        val library = loaded()
        val before = library.state.value
        device.calls.clear()
        for (failure in listOf(LibraryFailure.OFFLINE, LibraryFailure.SERVER)) library.synced(failure, hasChanged = false)
        assertSame(before, library.state.value)
        assertEquals(emptyList(), device.calls)

        library.deviceChanged()
        library.synced(LibraryFailure.UNSAFE_DATA, hasChanged = true)
        val unsafe = LibraryState.Failed(LibraryFailure.UNSAFE_DATA)
        assertEquals(unsafe, library.state.value)
        library.deviceChanged()
        library.synced(LibraryFailure.OFFLINE, hasChanged = true)
        settled()
        assertEquals(unsafe, library.state.value)
        library.synced(null, hasChanged = false)
        settled()
        assertEquals(1, library.shown.notes.size)
    }

    @Test
    fun `changes on this device show with no sync, the open note stays open, and a burst is read once more only`() = sessionTest {
        device.here = listOf(note(1))
        device.failure = { LibraryFailure.OFFLINE }
        val library = loaded()
        library.open(noteId(1))
        device.calls.clear()
        val gate = Gate()
        device.beforeRead = gate::pass
        library.deviceChanged()
        gate.untilArrived()
        device.here = listOf(note(2), note(3))
        repeat(5) { library.deviceChanged() }
        gate.open()
        settled()
        assertEquals(listOf("notes", "notes"), device.calls)
        assertEquals(listOf<String?>("Note 2", "Note 3"), library.titles)
        assertEquals(noteId(1), library.shown.open?.id)
        // Only a sync that ends well takes the line away.
        assertEquals(LibraryFailure.OFFLINE, library.shown.refreshFailure)
        library.synced(null, hasChanged = false)
        assertNull(library.shown.refreshFailure)
    }

    @Test
    fun `every way out clears the notes and the device's words while a sync runs, and nothing comes back`() {
        for ((name, screen, leave) in waysOut) sessionTest {
            device.here = listOf(note(1))
            device.arriving = listOf(note(1), note(2))
            val gate = Gate()
            device.beforeSyncEnds = gate::pass
            val library = library()
            unlocked(migrated)
            val load = library.load()
            gate.untilArrived()
            library.search.setQuery("Note")
            device.calls.clear()
            leave()
            assertEquals(LibraryState.Idle, library.state.value, name)
            assertEquals("", library.search.state.value.query, name)
            assertTrue("cleared" in device.calls, name)
            gate.open()
            load.join()
            assertEquals(LibraryState.Idle, library.state.value, name)
            assertEquals(screen, this.screen, name)
        }
    }

    @Test
    fun `a refused pull shows nothing, not even the notes that are here`() = sessionTest {
        device.here = listOf(note(1))
        val library = loaded()
        library.open(noteId(1))
        device.failure = { LibraryFailure.UNSAFE_DATA }
        library.load().join()
        assertEquals(LibraryState.Failed(LibraryFailure.UNSAFE_DATA), library.state.value)

        // Nor while the next try runs, nor when it cannot tell.
        val gate = Gate()
        device.beforeSyncEnds = gate::pass
        device.failure = { LibraryFailure.OFFLINE }
        val load = library.load()
        gate.untilArrived()
        assertEquals(LibraryState.Loading, library.state.value)
        gate.open()
        load.join()
        assertEquals(LibraryState.Failed(LibraryFailure.OFFLINE), library.state.value)
    }

    /** As after a lock, or a new start of the app. */
    @Test
    fun `notes the device holds since a refused pull stay off the screen until a sync ends well`() = sessionTest {
        device.here = listOf(note(1))
        device.isRefused = true
        val library = library()
        unlocked(migrated)
        for (failure in listOf(LibraryFailure.OFFLINE, LibraryFailure.SERVER, LibraryFailure.UNSAFE_DATA)) {
            device.failure = { failure }
            device.beforeSyncEnds = { assertEquals(LibraryState.Loading, library.state.value) }
            library.load().join()
            assertEquals(LibraryState.Failed(failure), library.state.value)
        }
        device.failure = { null }
        library.load().join()
        assertEquals(1, library.shown.notes.size)
    }

    @Test
    fun `an empty library that has once been whole shows as empty at once`() = sessionTest {
        device.hasAll = true
        val gate = Gate()
        device.beforeSyncEnds = gate::pass
        val library = library()
        unlocked(migrated)
        val load = library.load()
        gate.untilArrived()
        assertEquals(LibraryState.Loaded(emptyList(), isRefreshing = true), library.state.value)
        gate.open()
        load.join()
    }

    @Test
    fun `a session the server ended signs out`() = sessionTest {
        device.here = listOf(note(1))
        device.failure = { throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED) }
        val library = loaded()
        assertEquals(Screen.SIGN_IN, screen)
        assertEquals(LibraryState.Idle, library.state.value)
    }

    @Test
    fun `leaving a note that did not change builds no index`() = sessionTest {
        device.here = listOf(note(1), note(2))
        val library = loaded()
        library.search.setQuery("Note")
        settled()
        val index = assertNotNull(library.search.index)
        library.open(noteId(1))
        library.close()
        library.load().join()
        settled()
        assertSame(index, library.search.index)
        device.here = listOf(note(1, "Changed"), note(2))
        library.open(noteId(1))
        library.close()
        settled()
        assertNotSame(index, assertNotNull(library.search.index))
    }

    // What it shows

    @Test
    fun `the notes here show before the sync ends, and the new ones after`() = sessionTest {
        device.here = listOf(note(1))
        device.arriving = listOf(note(1, "Edited elsewhere"), note(2))
        val gate = Gate()
        device.beforeSyncEnds = gate::pass
        val library = library()
        unlocked(migrated)
        val load = library.load()
        gate.untilArrived()
        assertEquals(listOf<String?>("Note 1"), library.titles)
        assertTrue(library.shown.isRefreshing)
        gate.open()
        load.join()
        assertEquals(LibraryState.Loaded(library.shown.notes), library.state.value)
        assertEquals(listOf<String?>("Edited elsewhere", "Note 2"), library.titles)
        assertEquals(0, serverReads)
    }

    @Test
    fun `with nothing here, the first load waits for the sync and says why it failed`() {
        for (failure in LibraryFailure.entries + null) sessionTest {
            device.failure = { failure }
            assertEquals(if (failure == null) LibraryState.Loaded(emptyList()) else LibraryState.Failed(failure), loaded().state.value)
        }
    }

    @Test
    fun `offline, the notes here show with a line that says so`() = sessionTest {
        device.here = listOf(note(1))
        device.failure = { LibraryFailure.OFFLINE }
        val library = loaded()
        assertEquals(listOf<String?>("Note 1"), library.titles)
        assertEquals(LibraryFailure.OFFLINE, library.shown.refreshFailure)
    }

    @Test
    fun `a device that cannot be read says that, not that the server failed`() = sessionTest {
        device.beforeRead = { error("fake disk failure") }
        assertEquals(LibraryState.Failed(LibraryFailure.DEVICE), loaded().state.value)
    }

    // The open note

    @Test
    fun `an open note stays open when its row has gone, and closing it takes it off the list`() = sessionTest {
        device.here = listOf(note(1), note(2))
        val library = loaded()
        library.open(noteId(1))
        device.here = listOf(note(2))
        library.load().join()
        assertEquals(noteId(1), library.shown.open?.id)
        library.close()
        assertNull(library.shown.open)
        assertEquals(listOf<String?>("Note 2"), library.titles)
    }

    @Test
    fun `closing a note shows its unsent words at once, in their place`() = sessionTest {
        device.here = listOf(note(1), note(2))
        val library = loaded()
        library.open(noteId(2))
        device.here = listOf(note(1), note(2, "Edited here", minute = 59))
        device.calls.clear()
        library.close()
        assertEquals(listOf<String?>("Edited here", "Note 1"), library.titles)
        assertEquals(listOf("note"), device.calls)
    }

    @Test
    fun `a read that began before the note closed does not bring its old words back`() = sessionTest {
        device.here = listOf(note(1))
        val library = loaded()
        library.open(noteId(1))
        val gate = Gate()
        device.beforeRead = gate::pass
        val load = library.load()
        gate.untilArrived()
        device.here = listOf(note(1, "Edited here"))
        device.beforeRead = {}
        library.close()
        assertEquals(listOf<String?>("Edited here"), library.titles)
        gate.open()
        load.join()
        assertEquals(listOf<String?>("Edited here"), library.titles)
    }

    @Test
    fun `a new note opens empty, and is on the list only once it is stored`() = sessionTest {
        device.here = listOf(note(1))
        val library = loaded()
        library.openNew(noteId(7))
        assertEquals("", library.shown.open?.opened?.text?.title)
        library.close()
        assertEquals(listOf<String?>("Note 1"), library.titles)
        library.openNew(noteId(7))
        device.here = listOf(note(1), note(7, "Written here", minute = 59))
        library.close()
        assertEquals(listOf<String?>("Written here", "Note 1"), library.titles)
    }

    // A change of the reader's, and the tag filter

    private val Library.visible get() = shown.visible.map { it.opened?.text?.title }

    @Test
    fun `a tag that is deleted leaves the filter, so the notes it hid show again`() = sessionTest {
        device.here = listOf(note(1), note(2))
        device.tag(1, "Home", "Work")
        val library = loaded()
        library.toggleFilter("Work")
        library.toggleFilter("Home")
        library.toggleFilter("not a tag")
        assertEquals(listOf<String?>("Note 1"), library.visible)
        assertEquals(listOf("Work", "Home"), library.shown.filter.map { it.name })
        // Here, and then on another device.
        for ((name, left) in listOf("Home" to listOf("Work"), "Work" to emptyList())) {
            device.tags = device.tags.filter { it.id != name }
            if (name == "Home") library.changedHere(null) else library.deviceChanged()
            settled()
            assertEquals(left, library.shown.filter.map { it.name })
            assertEquals(left, library.shown.notes.first { it.id == noteId(1) }.tags.map { it.name })
        }
        assertEquals(listOf<String?>("Note 1", "Note 2"), library.visible)
    }

    @Test
    fun `a new name for a tag shows at once on its notes, the open one and the filter, and reads no note`() = sessionTest {
        device.here = listOf(note(1), note(2))
        device.tag(1, "a", "b")
        val library = loaded()
        library.toggleFilter("a")
        library.open(noteId(1))
        device.calls.clear()
        device.tags = listOf(ServerTagRow("a", "z"), ServerTagRow("b", "b"), ServerTagRow("c", "new"))
        library.changedHere(null)
        assertEquals(listOf("tags"), device.calls)
        assertEquals(listOf("b", "new", "z"), library.shown.tags.map { it.name })
        assertEquals(listOf("b", "z"), library.shown.open?.tags?.map { it.name })
        assertEquals(listOf("b", "z"), library.shown.notes.first { it.id == noteId(1) }.tags.map { it.name })
        assertEquals(listOf("z"), library.shown.filter.map { it.name })
        assertEquals(listOf<String?>("Note 1"), library.visible)
    }

    @Test
    fun `a read that began before a change does not undo it on screen`() = sessionTest {
        device.here = listOf(note(1), note(2))
        val library = loaded()
        library.open(noteId(2))
        val gate = Gate()
        device.beforeRead = gate::pass
        library.deviceChanged()
        gate.untilArrived()
        device.here = listOf(note(1), note(2).copy(pinned = true))
        library.changedHere(noteId(2))
        assertEquals(true, library.shown.open?.pinned)
        gate.open()
        settled()
        assertEquals(listOf(false, true), library.shown.notes.map { it.pinned })
        assertEquals(true, library.shown.open?.pinned)
    }

    @Test
    fun `the search runs over the filtered notes, and clearing the filter keeps the query and every note`() = sessionTest {
        device.here = listOf(note(1, "Fake sundial"), note(2, "Fake sundial too"), note(3))
        device.tag(1, "Work")
        val library = loaded()
        fun found() = (library.search.state.value.outcome as SearchOutcome.Ranked).notes.map { it.id }.toSet()
        // The index first, and then the search in it.
        suspend fun searched() = repeat(2) { settled() }
        library.toggleFilter("Work")
        library.search.setQuery("sundial")
        searched()
        assertEquals(setOf(noteId(1)), found())
        assertEquals(3, library.shown.notes.size)
        library.load().join()
        searched()
        assertEquals(setOf(noteId(1)), found())
        library.clearFilter()
        searched()
        assertEquals("sundial", library.search.state.value.query)
        assertEquals(setOf(noteId(1), noteId(2)), found())
        library.toggleFilter("Work")
        library.toggleFilter("Work")
        assertEquals(3, library.shown.visible.size)
    }

    @Test
    fun `the filter goes with a lock`() {
        for ((way, _, leave) in waysOut) sessionTest {
            device.here = listOf(note(1), note(2))
            device.tag(1, "Work")
            val library = loaded()
            library.toggleFilter("Work")
            leave()
            assertEquals(LibraryState.Idle, library.state.value, way)
        }
    }
}
