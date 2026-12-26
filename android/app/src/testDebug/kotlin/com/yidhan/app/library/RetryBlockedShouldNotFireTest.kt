package com.yidhan.app.library

import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.noteId
import com.yidhan.core.session.UnsentWork
import com.yidhan.core.sync.BlockedReason
import com.yidhan.core.sync.SchemaGuard
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.core.sync.SyncLine
import com.yidhan.core.sync.SyncLine.Retry
import com.yidhan.store.sync.queueCounts
import java.time.Instant
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancel
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** "Retry blocked changes" in the app (`RetryBlockedShouldNotFireTests.swift`). Where it must not fire comes first. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class RetryBlockedShouldNotFireTest {
    private var app = EditingApp()
    private val server get() = app.server
    private val notes get() = app.notes
    private val line get() = notes.syncLine
    private val counts get() = app.stored { it.queueCounts() }.run { pending to blocked }

    @AfterTest
    fun stop() = app.scope.cancel()

    /** Unlocked with note 1, and an edit of it that the server has refused. */
    private fun blocked(status: Int = 403) {
        server.put(app.rows.note(1, "One"))
        app.unlock()
        notes.enterFront()
        app.until { server.open == 1 }
        app.pass()
        server.fails = status
        app.save(1, "Mine")
        notes.conflictSettled()
        app.until { counts.second == 1L && line is SyncLine.Blocked }
    }

    private val available = SyncLine.Blocked(1, BlockedReason.UNKNOWN, Retry.AVAILABLE)

    // Where it must not fire

    @Test
    fun `a real account has no line, and a retry asks the server nothing`() {
        app = EditingApp(mayEdit = false)
        app.unlock()
        app.goOnline(false)
        app.goOnline(true)
        notes.retryBlocked()
        app.pass(60.seconds)
        assertEquals(SyncLine.Hidden, line)
        assertEquals(0, server.requests.get())
        assertEquals(emptyList(), app.files)
    }

    @Test
    fun `with nothing blocked there is no line, and a retry sends nothing`() {
        server.put(app.rows.note(1, "One"))
        app.unlock()
        assertEquals(SyncLine.Hidden, line)
        val before = server.requests.get()
        notes.retryBlocked()
        app.pass()
        assertEquals(before, server.requests.get())
    }

    @Test
    fun `offline a retry changes nothing and says why`() {
        blocked()
        app.goOnline(false)
        assertEquals(available.copy(retry = Retry.OFFLINE), line)
        val before = app.stored { it.queueEntries() } to server.requests.get()
        notes.retryBlocked()
        app.pass()
        assertEquals(before, app.stored { it.queueEntries() } to server.requests.get())
        server.fails = null
        app.goOnline(true)
        assertEquals(available, line)
        // The network alone brings nothing back.
        app.pass(130.seconds)
        assertEquals(0L to 1L, counts)
    }

    @Test
    fun `a server that refuses for good is asked once for each retry, refresh or unlock, and never by the clock`() {
        blocked()
        val tries = { app.stored { it.queueEntries().single().lastAttemptAt } }
        fun asksOnce(what: String, action: () -> Unit) {
            val last = tries()
            action()
            app.until { tries() != last && counts == 0L to 1L && (line as? SyncLine.Blocked)?.retry == Retry.AVAILABLE }
            val after = tries()
            app.pass(130.seconds)
            notes.leaveFront()
            notes.enterFront()
            app.pass(5.seconds)
            assertEquals(after, tries(), what)
        }
        asksOnce("Retry") { notes.retryBlocked() }
        asksOnce("a refresh") { app.wait { notes.refresh() } }
        asksOnce("an unlock") {
            app.session.lock()
            assertEquals(SyncLine.Hidden, line)
            app.unlockAgain()
        }
        assertEquals(emptyList(), server.writes)
    }

    @Test
    fun `a second tap does nothing while a retry runs, and the change goes once`() {
        blocked()
        server.fails = null
        server.holding = CompletableDeferred()
        notes.retryBlocked()
        assertEquals(available.copy(retry = Retry.RUNNING), line)
        app.pass()
        notes.retryBlocked()
        app.pass()
        assertEquals(available.copy(retry = Retry.RUNNING), line)
        server.holding!!.complete(Unit)
        app.until { line == SyncLine.Hidden }
        assertEquals(0L to 0L, counts)
        assertEquals(listOf("update ${noteId(1)}"), server.writes)
    }

    @Test
    fun `a lock in the middle of a retry leaves the change waiting, for the background to send`() {
        blocked()
        server.fails = null
        server.holding = CompletableDeferred()
        notes.retryBlocked()
        app.pass()
        app.session.lock()
        app.pass()
        assertEquals(SyncLine.Hidden, line)
        assertEquals(1L to 0L, counts)
        assertTrue(app.sends.isScheduled)
        assertEquals(emptyList(), server.writes)
        server.holding = null
        assertTrue(app.wait { notes.sendInBackground(app.account.userId) })
        assertEquals(listOf("update ${noteId(1)}"), server.writes)
    }

    @Test
    fun `a database that is behind keeps the change blocked, and says so`() {
        blocked()
        app.scope.cancel()
        app = EditingApp(server = server)
        server.fails = null
        app.schema = SchemaVersionRead.Version(0)
        app.unlock()
        assertEquals(available.copy(retry = Retry.DATABASE_BEHIND), line)
        notes.retryBlocked()
        app.pass()
        assertEquals(0L to 1L, counts)
        // The refresh that finds it up to date sends it.
        app.schema = SchemaVersionRead.Version(SchemaGuard.REQUIRED_VERSION)
        app.wait { notes.refresh() }
        app.until { counts == 0L to 0L }
        assertEquals(SyncLine.Hidden, line)
    }

    // Where it does

    @Test
    fun `blocked words go with a retry, a refresh or the next unlock`() {
        for (action in listOf<() -> Unit>(
            { notes.retryBlocked() }, { app.wait { notes.refresh() } }, { app.session.lock(); app.unlockAgain() },
            // Also without a network at that moment.
            { app.goOnline(false); app.session.lock(); app.unlockAgain(); app.goOnline(true) },
        )) {
            app.scope.cancel()
            app = EditingApp()
            app.context.deleteDatabase(app.database.name)
            blocked()
            server.fails = null
            action()
            app.until { counts == 0L to 0L && line == SyncLine.Hidden }
            assertEquals(listOf("update ${noteId(1)}"), server.writes)
        }
    }

    @Test
    fun `a pin, a trash and a delete for good that were blocked go too`() {
        val at = Instant.now().toString()
        for (number in 1..3) server.put(app.rows.note(number, "Note $number", deletedAt = at.takeIf { number == 3 }))
        app.unlock()
        server.fails = 403
        notes.actions.setPinned(noteId(1), true)
        notes.actions.moveToTrash(noteId(2))
        notes.actions.deletePermanently(noteId(3))
        app.until { line.text == "3 changes blocked: ${BlockedReason.UNKNOWN}" }
        server.fails = null
        notes.retryBlocked()
        app.until { counts == 0L to 0L }
        assertEquals(setOf(noteId(1), noteId(2)), server.notes.keys.toSet())
        assertTrue(server.notes.getValue(noteId(1)).pinned)
        assertTrue(server.notes.getValue(noteId(2)).deletedAt != null)
    }

    @Test
    fun `another device's words show up as a conflict once the blocked words are sent again`() {
        blocked()
        server.fails = null
        server.put(app.rows.note(1, "Theirs"))
        app.pass(61.seconds)
        assertEquals(0L to 1L, counts)
        assertEquals(null, app.shown.open)
        notes.retryBlocked()
        app.until { (app.library.state.value as? LibraryState.Loaded)?.open?.id == noteId(1) }
        assertIs<NoteView.InConflict>(app.wait { notes.read(noteId(1)) })
    }

    @Test
    fun `what waits for 30 seconds shows, and offline shows`() {
        server.put(app.rows.note(1, "One"))
        app.unlock()
        server.isDown = true
        app.save(1, "Mine")
        notes.conflictSettled()
        app.pass(20.seconds)
        assertEquals(SyncLine.Hidden, line)
        app.pass(15.seconds)
        assertEquals(SyncLine.Pending(1), line)
        app.goOnline(false)
        assertEquals(SyncLine.Offline, line)
        server.isDown = false
        app.goOnline(true)
        app.wait { notes.refresh() }
        app.until { line == SyncLine.Hidden }
    }

    @Test
    fun `the question before a sign-out says that some of it is blocked`() {
        blocked()
        app.wait { app.session.requestSignOut().join() }
        assertEquals(UnsentWork.Notes(1, hasBlocked = true), app.session.state.value.signOutQuestion)
    }
}
