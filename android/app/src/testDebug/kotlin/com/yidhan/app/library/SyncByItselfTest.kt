package com.yidhan.app.library

import android.database.sqlite.SQLiteDatabase
import android.os.SystemClock
import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.noteId
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.sync.SchemaGuard
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.core.vault.webAccount
import com.yidhan.store.SyncStatus
import com.yidhan.store.sync.dismissConflict
import java.time.Instant
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Sync that nobody asks for: live, by the clock, after a failure, and with the app in the background
 * or ended. Where it must not run comes first.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class SyncByItselfTest {
    private var app = EditingApp()
    private val apps = mutableListOf(app)
    private val server get() = app.server
    private val notes get() = app.notes

    @AfterTest
    fun stop() = apps.forEach { it.scope.cancel() }

    private fun use(next: EditingApp) {
        app = next
        apps += next
    }

    /** The app is ended with all it was doing, and started again on the same phone. */
    private fun restart(isRemembered: Boolean = true) {
        app.scope.cancel()
        use(EditingApp(server = server, isRemembered = isRemembered))
    }

    private fun openInFront(vararg rows: ServerNoteRow) {
        rows.forEach(server::put)
        app.unlock()
        notes.enterFront()
        app.until { server.open == 1 }
        app.pass()
    }

    private fun note(number: Int, title: String) = app.rows.note(number, title)

    private fun save(number: Int, title: String) = app.save(number, title)

    private val waiting get() = app.waiting

    private fun send(user: LowercaseUuid = app.account.userId) = app.wait { notes.sendInBackground(user) }

    // Where it must not run

    @Test
    fun `a real account follows nothing and leaves nothing for the background`() {
        use(EditingApp(mayEdit = false))
        app.unlock()
        notes.enterFront()
        app.pass(130.seconds)
        app.goOnline(true)
        assertTrue(send())
        notes.leaveFront()
        app.session.lock()
        assertEquals(0 to 0, server.opened to server.requests.get())
        assertFalse(app.sends.isScheduled)
        assertEquals(emptyList(), app.files)
    }

    @Test
    fun `nothing syncs while locked, in the background or offline, and each stops the stream`() {
        openInFront(note(1, "One"))
        val out = listOf<Pair<String, () -> Unit>>(
            "locked" to { app.session.lock() },
            "background" to { notes.leaveFront() },
            "offline" to { app.goOnline(false) },
        )
        val back = listOf<() -> Unit>({ app.unlockAgain() }, { notes.enterFront() }, { app.goOnline(true) })
        for ((way, comesBack) in out.zip(back)) {
            way.second()
            app.until { server.open == 0 }
            app.pass()
            val before = server.requests.get() to server.opened
            app.pass(200.seconds)
            // A note that would be there if anything had synced.
            assertEquals(before, server.requests.get() to server.opened, way.first)
            comesBack()
            app.until { server.open == 1 }
            app.pass()
            assertEquals(1, server.open, way.first)
        }
    }

    @Test
    fun `nothing syncs before the unlock, and the front alone starts nothing`() {
        app.wait { app.session.start().join() }
        notes.enterFront()
        app.goOnline(true)
        app.pass(130.seconds)
        app.wait { app.session.signIn("a@example.test", "fake-password").join() }
        app.pass(130.seconds)
        assertEquals(0 to 0, server.opened to server.requests.get())
        assertEquals(emptyList(), app.files)
    }

    @Test
    fun `the background sends nothing for a signed-out account, or for another one`() {
        app.unlock()
        save(1, "Mine")
        // The server ends the session, which keeps the notes here. Then another account signs in.
        server.hasEnded = true
        app.wait { app.library.load().join() }
        assertEquals(Screen.SIGN_IN, app.session.state.value.screen)
        val before = server.requests.get()
        assertTrue(send())
        assertEquals(before to 1L, server.requests.get() to waiting)

        val other = webAccount("migrated-other-user")
        use(EditingApp(account = other, server = MemoryServer(other.userId), isRemembered = true))
        app.wait { app.session.start().join() }
        val mine = apps.first()
        assertTrue(send(mine.account.userId))
        assertTrue(send(other.userId))
        assertEquals(before, mine.server.requests.get())
        assertEquals(0, server.requests.get())
        assertEquals(1L, mine.waiting)
        assertFalse(app.database.exists())
    }

    @Test
    fun `the background makes no request when nothing waits`() {
        app.unlock()
        notes.leaveFront()
        assertFalse(app.sends.isScheduled)
        val before = server.requests.get() to app.schemaReads
        assertTrue(send())
        assertEquals(before, server.requests.get() to app.schemaReads)
    }

    @Test
    fun `a database that is behind takes nothing from the background, and is tried again later`() {
        app.unlock()
        save(1, "One")
        restart()
        app.schema = SchemaVersionRead.Version(0)
        app.wait { app.session.start().join() }
        assertFalse(send())
        assertEquals(emptyList(), server.writes)
        app.schema = SchemaVersionRead.Version(SchemaGuard.REQUIRED_VERSION)
        assertTrue(send())
        assertEquals(listOf("insert ${noteId(1)}"), server.writes)
    }

    @Test
    fun `Not now stays, whatever syncs, and also while the note reads itself again`() {
        openInFront(note(1, "One"))
        makeConflict()
        app.until { app.shown.open?.id == noteId(1) }
        assertIs<NoteView.InConflict>(app.wait { notes.read(noteId(1)) })
        app.stored { it.dismissConflict(noteId(1)) }
        assertIs<NoteView.InConflict>(app.wait { notes.read(noteId(1), isOpening = false) })
        app.library.close()
        server.putLive(note(2, "Two"))
        app.until { "Two" in app.titles }
        app.pass(130.seconds)
        app.goOnline(false)
        app.goOnline(true)
        app.pass()
        notes.leaveFront()
        notes.enterFront()
        app.pass(70.seconds)
        assertNull(app.shown.open)
    }

    /** Both sides change note 1, and this side's words are sent. */
    private fun makeConflict() {
        server.put(note(1, "Theirs"))
        save(1, "Mine")
        app.pass(70.seconds)
        app.until { app.stored { it.note(noteId(1)) }?.syncStatus == SyncStatus.CONFLICT }
    }

    // Where it does

    @Test
    fun `another device's change shows at once, with no request for the list`() {
        openInFront(note(1, "One"))
        val before = server.requests.get()
        server.putLive(note(2, "Two"))
        app.until { app.titles == listOf("Two", "One") }
        assertEquals(before, server.requests.get())
        server.putLive(note(1, "One, changed"))
        app.until { "One, changed" in app.titles }
        assertFalse(app.shown.isRefreshing)
    }

    @Test
    fun `a change the stream missed comes within a minute, and on each return`() {
        openInFront(note(1, "One"))
        server.put(note(2, "Two"))
        app.pass(30.seconds)
        assertFalse("Two" in app.titles)
        app.pass(31.seconds)
        app.until { "Two" in app.titles }

        notes.leaveFront()
        server.put(note(3, "Three"))
        notes.enterFront()
        app.until { "Three" in app.titles }

        app.goOnline(false)
        server.put(note(4, "Four"))
        app.goOnline(true)
        app.until { "Four" in app.titles }
    }

    @Test
    fun `a library that opened offline fills when the network is back`() {
        server.put(note(1, "One"))
        app.isOnline = false
        app.unlock()
        assertEquals(LibraryState.Failed(LibraryFailure.OFFLINE), app.library.state.value)
        notes.enterFront()
        app.pass()
        assertEquals(0, server.opened)
        app.goOnline(true)
        app.until { (app.library.state.value as? LibraryState.Loaded)?.notes?.size == 1 }
    }

    @Test
    fun `an unsafe row that a timed sync finds takes the list away, and a good sync brings it back`() {
        openInFront(note(1, "One"))
        server.put(app.rows.plaintext(2))
        app.pass(61.seconds)
        app.until { app.library.state.value == LibraryState.Failed(LibraryFailure.UNSAFE_DATA) }
        server.notes.remove(noteId(2))
        app.pass(61.seconds)
        app.until { app.library.state.value is LibraryState.Loaded }
        assertEquals(listOf<String?>("One"), app.titles)
    }

    @Test
    fun `after unsafe data no lock, no new start and no failed sync brings the notes back, until a pull ends well`() {
        openInFront(note(1, "One"))
        server.put(app.rows.plaintext(2))
        app.wait { notes.refresh() }
        val unsafe = LibraryState.Failed(LibraryFailure.UNSAFE_DATA)
        assertEquals(unsafe, app.library.state.value)
        assertEquals(unsafe, statesOf { app.session.lock(); app.unlockAgain() }.last())
        // It cannot tell, twice.
        app.goOnline(false)
        app.session.lock()
        assertEquals(LibraryState.Failed(LibraryFailure.OFFLINE), statesOf { app.unlockAgain() }.last())
        statesOf { app.wait { notes.refresh() } }
        // The process has ended meanwhile.
        restart(isRemembered = false)
        assertEquals(unsafe, statesOf { app.unlock() }.last())
        server.notes.remove(noteId(2))
        app.wait { notes.refresh() }
        assertEquals(listOf<String?>("One"), app.titles)
        app.session.lock()
        app.isOnline = false
        app.unlockAgain()
        assertEquals(listOf<String?>("One"), app.titles)
    }

    /** What the library shows during [body], which must never be notes. */
    private fun statesOf(body: () -> Unit): List<LibraryState> {
        val states = mutableListOf<LibraryState>()
        val watching = app.scope.launch { app.library.state.collect { states += it } }
        body()
        watching.cancel()
        assertEquals(emptyList(), states.filterIsInstance<LibraryState.Loaded>())
        return states
    }

    @Test
    fun `a session that ended signs out, and keeps the notes here`() {
        openInFront(note(1, "One"))
        save(1, "Mine")
        server.hasEnded = true
        app.pass(61.seconds)
        app.until { app.session.state.value.screen == Screen.SIGN_IN }
        assertEquals(0, server.open)
        assertTrue(app.database.exists())
        assertEquals(1L, waiting)
    }

    @Test
    fun `a change the server failed on goes again by itself, when its delay is over`() {
        openInFront(note(1, "One"))
        server.fails = 503
        save(1, "Mine")
        app.wait { notes.refresh() }
        assertEquals(1L, waiting)
        assertEquals(emptyList(), server.writes)
        server.fails = null
        // The store's delays run on the real clock. Long before the timed sync.
        val start = SystemClock.uptimeMillis()
        app.until { app.pass(0.1.seconds); waiting == 0L }
        assertTrue(SystemClock.uptimeMillis() - start < 30_000)
        assertEquals(listOf("update ${noteId(1)}"), server.writes)
    }

    @Test
    fun `a save that fails in the background is not tried again by the app itself`() {
        openInFront(note(1, "One"))
        notes.leaveFront()
        server.fails = 503
        save(1, "Mine")
        // A send that a late save asks for.
        notes.conflictSettled()
        app.pass()
        server.fails = null
        val before = server.requests.get()
        val end = System.nanoTime() + 6_000_000_000
        while (System.nanoTime() < end) app.pass(1.seconds)
        assertEquals(before to 1L, server.requests.get() to waiting)
    }

    @Test
    fun `no retry runs once the vault has locked`() {
        openInFront(note(1, "One"))
        server.fails = 503
        save(1, "Mine")
        app.wait { notes.refresh() }
        app.session.lock()
        assertTrue(app.sends.isScheduled)
        server.fails = null
        val before = server.requests.get()
        app.pass(130.seconds)
        assertEquals(before, server.requests.get())
    }

    @Test
    fun `a conflict opens after the unlock, also one put off before, and one that a sync finds`() {
        openInFront(note(1, "One"), note(2, "Two"))
        makeConflict()
        app.until { app.shown.open?.id == noteId(1) }
        app.stored { it.dismissConflict(noteId(1)) }
        app.library.close()

        app.session.lock()
        app.unlockAgain()
        assertEquals(noteId(1), app.wait { notes.noteToOpen() })
        assertNull(app.wait { notes.noteToOpen() })
    }

    @Test
    fun `a conflict of a note in the trash opens after a refresh`() {
        server.put(note(1, "One"))
        app.unlock()
        app.goOnline(false)
        save(1, "Mine")
        notes.actions.moveToTrash(noteId(1))
        server.put(note(1, "Theirs"))
        app.goOnline(true)
        app.wait { notes.refresh() }
        assertEquals(emptyList(), app.titles)
        assertEquals(noteId(1), app.shown.open?.id)
        assertIs<NoteView.InConflict>(app.wait { notes.read(noteId(1)) })
    }

    @Test
    fun `a conflict that a sync finds waits while another note is open`() {
        openInFront(note(1, "One"), note(2, "Two"))
        app.library.open(noteId(2))
        makeConflict()
        app.pass()
        assertEquals(noteId(2), app.shown.open?.id)
        app.library.close()
        app.pass(61.seconds)
        app.until { app.shown.open?.id == noteId(1) }
        val conflicts = assertIs<NoteView.InConflict>(app.wait { notes.read(noteId(1)) }).conflicts
        val preview = checkNotNull(app.wait { conflicts.preview(noteId(1)) })
        app.wait { conflicts.resolve(preview, ConflictChoice.LOCAL) }
        notes.conflictSettled()
        app.until { waiting == 0L }
        assertTrue("update ${noteId(1)}" in server.writes)
    }

    // In the background

    @Test
    fun `what waits is left to the background on a lock and on leaving the app, and goes with no key`() {
        app.unlock()
        save(1, "One")
        notes.leaveFront()
        assertTrue(app.sends.isScheduled)
        app.sends.cancel()
        app.session.lock()
        assertTrue(app.sends.isScheduled)
        assertNull(notes.held())

        assertTrue(send())
        assertEquals(listOf("insert ${noteId(1)}"), server.writes)
        app.unlockAgain()
        assertEquals(listOf<String?>("One"), app.titles)
    }

    @Test
    fun `what Delete all writes behind a lock is left to the background too`() {
        server.put(note(1, "One").copy(deletedAt = Instant.now().toString()))
        app.unlock()
        // Holds up the write until the vault has locked.
        val other = SQLiteDatabase.openDatabase(app.database.path, null, SQLiteDatabase.OPEN_READWRITE)
        other.beginTransaction()
        notes.actions.deletePermanently(listOf(noteId(1)))
        app.pass()
        app.session.lock()
        assertFalse(app.sends.isScheduled)
        other.endTransaction()
        other.close()
        app.until { app.sends.isScheduled }
        assertTrue(send())
        assertEquals(emptySet(), server.notes.keys.toSet())
    }

    @Test
    fun `an app started for it alone sends what waits, and asks for no passphrase`() {
        app.unlock()
        save(1, "One")
        restart()
        app.wait { app.session.start().join() }
        assertEquals(Screen.LOCKED, app.session.state.value.screen)
        assertTrue(send())
        assertEquals(listOf("insert ${noteId(1)}"), server.writes)
        assertEquals(Screen.LOCKED, app.session.state.value.screen)
        assertEquals(0, server.opened)
    }

    @Test
    fun `without an answer the background tries again later`() {
        app.unlock()
        save(1, "One")
        app.session.lock()
        server.isDown = true
        assertFalse(send())
        server.isDown = false
        assertTrue(send())
        assertEquals(1, server.writes.size)
    }

    /** The app is ended while its writes are at the server: before they are done, or with the answers on their way. */
    @Test
    fun `an app killed in the middle of a push sends nothing twice`() {
        for (isDone in listOf(false, true)) {
            use(EditingApp(server = MemoryServer(app.account.userId)))
            app.context.deleteDatabase(app.database.name)
            server.put(note(2, "Two"))
            app.unlock()
            save(1, "New")
            save(2, "Two, changed")
            if (isDone) {
                server.losesAnswer = true
                app.wait { notes.sendInBackground(app.account.userId) }
                server.losesAnswer = false
            } else {
                server.holding = CompletableDeferred()
                app.scope.async { notes.sendInBackground(app.account.userId) }
                app.pass()
            }
            assertEquals(2L, waiting)
            restart()
            server.holding = null
            app.wait { app.session.start().join() }
            assertTrue(send())
            app.wait { app.session.unlock(app.account.passphrase.toCharArray()).join() }
            app.wait { app.library.load().join() }

            assertEquals(0L, waiting)
            assertEquals(1, server.writes.count { it == "insert ${noteId(1)}" }, "done $isDone")
            assertEquals(setOf(noteId(1), noteId(2)), server.notes.keys.toSet())
            // No conflict with itself, and no second copy.
            assertEquals(setOf<String?>("New", "Two, changed"), app.titles.toSet())
            assertEquals(setOf(SyncStatus.SYNCED), app.stored { store -> listOf(1, 2).map { store.note(noteId(it))!!.syncStatus } }.toSet())
        }
    }
}
