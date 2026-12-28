package com.yidhan.app.library

import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.noteId
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.ClientVersionStatus
import com.yidhan.core.sync.SyncLine
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class ClientVersionSyncTest {
    @Test
    fun `missing min_android_version column 42703 fails open and never becomes databaseBehind`() = runBlocking {
        val app = EditingApp()
        app.clientVersion = ClientVersionRead.Refused("42703", """column schema_version.min_android_version does not exist""")

        app.unlock()
        app.pass()

        assertNull(app.notes.clientOutdated)
        assertFalse(app.clientVersionGate.blocksSends)
        assertTrue(app.clientVersionReads >= 1)

        // Local save and push both succeed.
        app.save(1, "Allowed")
        assertTrue(app.notes.sendInBackground(app.account.userId))
        app.pass()
        assertEquals(0L, app.waiting)
    }

    @Test
    fun `outdated client blocks sends while keeping local saves and pulls allowed`() = runBlocking {
        val app = EditingApp()
        app.server.put(app.rows.note(1, "From server"))
        app.clientVersion = ClientVersionRead.MinVersion(2)

        app.unlock()
        app.pass()

        // Outdated state is set, NOT databaseBehind.
        assertEquals(ClientVersionStatus.ClientOutdated(1, 2), app.notes.clientOutdated)
        assertTrue(app.clientVersionGate.blocksSends)

        // Pull STILL succeeded even though the client is outdated!
        assertEquals(listOf("From server"), app.titles)

        // Local save succeeds and queues, but zero writes go to the server.
        app.save(2, "Saved on phone")
        assertEquals(1L, app.waiting)
        val writesBefore = app.server.notes.size
        assertTrue(app.notes.sendInBackground(app.account.userId))
        app.pass()
        assertEquals(1L, app.waiting)
        assertEquals(writesBefore, app.server.notes.size)

        // Offline drop retains the confirmed outdated floor.
        app.goOnline(false)
        app.notes.refreshClientVersion()
        assertEquals(ClientVersionStatus.ClientOutdated(1, 2), app.notes.clientOutdated)

        // Lowering min_android_version on the server unblocks and sends the queued local edit!
        app.clientVersion = ClientVersionRead.MinVersion(1)
        app.goOnline(true)
        app.notes.checkClientVersionAndResume()
        app.pass()

        assertNull(app.notes.clientOutdated)
        assertFalse(app.clientVersionGate.blocksSends)
        assertEquals(0L, app.waiting)
        assertNotNull(app.server.notes[noteId(2)])
    }

    @Test
    fun `rechecks on send without caching Ok forever`() = runBlocking {
        val app = EditingApp()
        app.clientVersion = ClientVersionRead.MinVersion(1)
        app.unlock()
        app.pass()
        assertNull(app.notes.clientOutdated)

        // First save sends while min_android_version == 1.
        app.save(1, "First")
        assertTrue(app.notes.sendInBackground(app.account.userId))
        app.pass()
        assertEquals(0L, app.waiting)

        // Server raises min_android_version = 2 while session is open.
        app.clientVersion = ClientVersionRead.MinVersion(2)
        val readsBefore = app.clientVersionReads

        // Next send rechecks min_android_version and blocks!
        app.save(2, "Second")
        assertTrue(app.notes.sendInBackground(app.account.userId))
        app.pass()

        assertTrue(app.clientVersionReads > readsBefore)
        assertEquals(ClientVersionStatus.ClientOutdated(1, 2), app.notes.clientOutdated)
        assertEquals(1L, app.waiting)
        assertNull(app.server.notes[noteId(2)])
    }
}
