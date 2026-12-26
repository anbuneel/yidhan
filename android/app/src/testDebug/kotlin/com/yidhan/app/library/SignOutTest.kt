package com.yidhan.app.library

import android.database.sqlite.SQLiteDatabase
import com.yidhan.app.session.AccountGateway
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.noteId
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.DeletionState.Step
import com.yidhan.core.session.FakeDeletion
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.UnsentWork
import com.yidhan.core.vault.webAccount
import java.io.File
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
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.serialization.json.JsonObject
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** What a sign-out takes off the phone, and what it must leave. Where it must not delete comes first. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class SignOutTest {
    private val other = webAccount("migrated-other-user").userId
    private var app = EditingApp()
    private val apps = mutableListOf(app)
    private val session get() = app.session
    private val server get() = app.server
    private val question get() = session.state.value.signOutQuestion

    @AfterTest
    fun stop() = apps.forEach { it.scope.cancel() }

    private fun use(next: EditingApp) {
        app = next
        apps += next
    }

    private fun restart(isRemembered: Boolean) {
        app.scope.cancel()
        use(EditingApp(server = server, isRemembered = isRemembered))
    }

    private fun askToSignOut() = app.wait { session.requestSignOut().join() }

    private fun assertSignedOut() = assertEquals(Screen.SIGN_IN, session.state.value.screen)

    // Where it must not delete

    @Test
    fun `with something unsent it asks first, and Cancel changes nothing`() {
        server.put(app.rows.note(1, "One"))
        app.unlock()
        app.save(1, "Mine")
        app.save(2, "New")
        askToSignOut()
        assertEquals(UnsentWork.Notes(2), question)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        session.cancelSignOut()
        app.pass()
        assertNull(question)
        assertEquals(2L, app.waiting)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
    }

    @Test
    fun `locked, in an app just started, it still knows what is unsent`() {
        app.unlock()
        app.save(1, "Mine")
        restart(isRemembered = true)
        app.wait { session.start().join() }
        askToSignOut()
        assertEquals(UnsentWork.Notes(1), question)
    }

    @Test
    fun `a lock takes the question away, and its answer then does nothing`() {
        app.unlock()
        app.save(1, "Mine")
        askToSignOut()
        session.lock()
        assertNull(question)
        session.confirmSignOut()
        app.pass()
        assertEquals(Screen.LOCKED, session.state.value.screen)
        assertEquals(1L, app.waiting)
    }

    @Test
    fun `kept words count, and a file that does not open is never taken for nothing`() {
        app.unlock()
        app.keptWords.writeText("not readable here")
        askToSignOut()
        assertEquals(UnsentWork.Notes(1), question)
        session.cancelSignOut()
        // Whether they are of this note, nobody can say.
        app.save(1, "Mine")
        askToSignOut()
        assertEquals(UnsentWork.Unknown, question)
        session.cancelSignOut()

        app.keptWords.delete()
        restart(isRemembered = true)
        app.database.writeText("not a database")
        app.wait { session.start().join() }
        askToSignOut()
        assertEquals(UnsentWork.Unknown, question)
    }

    @Test
    fun `a sign-out that asked nothing leaves unsent notes for the reader's return`() {
        app.unlock()
        app.save(1, "Mine")
        app.wait { session.signOut().join() }
        assertSignedOut()
        assertEquals(1L, app.waiting)
        assertFalse(app.sends.isScheduled)

        app.unlock()
        assertEquals(listOf<String?>("Mine"), app.titles)
        assertEquals(listOf("insert ${noteId(1)}"), server.writes)
    }

    @Test
    fun `a session the server ended keeps everything`() {
        app.unlock()
        app.save(1, "Mine")
        server.hasEnded = true
        app.wait { app.library.load().join() }
        assertSignedOut()
        app.pass()
        assertEquals(1L, app.waiting)
    }

    /** What a lost Keystore key looks like from here: the app starts and nobody is signed in. */
    @Test
    fun `a sign-in the phone has lost keeps everything, and the next one sends it`() {
        app.unlock()
        app.save(1, "Mine")
        restart(isRemembered = false)
        app.wait { session.start().join() }
        assertSignedOut()
        app.pass()
        assertEquals(1L, app.waiting)
        assertEquals(emptyList(), server.writes)
        app.unlock()
        assertEquals(listOf<String?>("Mine"), app.titles)
        assertEquals(listOf("insert ${noteId(1)}"), server.writes)
    }

    private fun letGo() {
        app.wait { session.deletion.begin().join() }
        app.wait { session.deletion.letGo().join() }
    }

    private fun confirmDeletion() = app.wait { session.deletion.confirm(FakeDeletion.PASSWORD).join() }

    @Test
    fun `letting go of the account asks first too, and Cancel leaves every file`() {
        app.unlock()
        app.save(1, "Mine")
        app.keptWords.writeText("not readable here")
        val files = app.files.toSet()
        letGo()
        assertEquals(UnsentWork.Unknown, assertIs<Step.AskUnsent>(session.deletion.state.value.step).work)
        session.deletion.cancel()
        app.pass()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(files, app.files.toSet())
        assertEquals(1L, app.waiting)
    }

    @Test
    fun `a store whose files would not go does not open, so no later launch deletes a signed-in user's notes`() {
        app.unlock()
        app.scope.cancel()
        // A sign-out left it, and one of the two files cannot be deleted.
        File(app.context.filesDir, "signed-out-${app.account.userId}").createNewFile()
        val stuck = File(app.keptWords.apply { mkdirs() }, "stuck").apply { createNewFile() }
        server.put(app.rows.note(1, "One"))
        use(EditingApp(server = server))
        app.unlock()
        assertEquals(LibraryState.Failed(LibraryFailure.DEVICE), app.library.state.value)
        assertFalse(app.database.exists())

        stuck.delete()
        app.wait { app.notes.refresh() }
        assertEquals(listOf<String?>("One"), app.titles)
        app.save(1, "Mine")
        restart(isRemembered = true)
        app.pass()
        assertEquals(1L, app.waiting)
    }

    /** "Delete all" writes off the main thread. A sign-out that counts too early would delete the files with it unsent. */
    @Test
    fun `a sign-out in the middle of Delete all waits for it, and asks about what it left to send`() {
        server.put(app.rows.note(1, "One", deletedAt = Instant.now().toString()))
        app.unlock()
        app.goOnline(false)
        val other = SQLiteDatabase.openDatabase(app.database.path, null, SQLiteDatabase.OPEN_READWRITE)
        other.beginTransaction()
        app.notes.actions.deletePermanently(listOf(noteId(1)))
        app.pass()
        val asking = session.requestSignOut()
        app.pass()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        other.endTransaction()
        other.close()
        app.wait { asking.join() }
        assertEquals(UnsentWork.Notes(1), question)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
    }

    @Test
    fun `another user's files stay`() {
        val theirs = listOf(File(app.database.parentFile, "notes-$other.sqlite"), File(app.context.filesDir, "kept-words-$other"))
        app.unlock()
        theirs.forEach { it.writeText("theirs") }
        app.save(1, "Mine")
        askToSignOut()
        assertEquals(UnsentWork.Notes(1), question)
        session.confirmSignOut()
        app.until { app.files.isEmpty() }
        assertEquals(listOf("theirs", "theirs"), theirs.map { it.readText() })
    }

    // Where it does

    @Test
    fun `with nothing unsent it signs out at once and leaves nothing of the account`() {
        server.put(app.rows.note(1, "One"))
        app.unlock()
        assertTrue(app.database.exists())
        askToSignOut()
        assertSignedOut()
        app.until { app.files.isEmpty() }
        assertEquals(emptyList(), server.writes)
    }

    @Test
    fun `a sign-out during a send leaves nothing of that account, and nothing more goes`() {
        app.unlock()
        app.notes.enterFront()
        // The sync this starts is over, or it could send the first of them.
        app.until { server.open == 1 }
        app.pass()
        app.save(1, "Mine")
        app.save(2, "Mine too")
        server.holding = CompletableDeferred()
        app.notes.conflictSettled()
        app.pass()
        askToSignOut()
        assertEquals(UnsentWork.Notes(2), question)
        session.confirmSignOut()
        assertSignedOut()
        app.until { app.files.isEmpty() }
        server.holding?.complete(Unit)
        val before = server.requests.get()
        app.pass(130.seconds)
        app.wait { app.notes.sendInBackground(app.account.userId) }
        assertEquals(before to 0, server.requests.get() to server.open)
        assertEquals(emptyList(), app.files)
        assertFalse(app.sends.isScheduled)

        // Back in, the phone has what the server has.
        app.unlock()
        assertEquals(server.notes.keys.toSet(), app.shown.notes.map { it.id }.toSet())
    }

    @Test
    fun `a sign-out the app does not live to finish is finished at the next launch`() {
        app.unlock()
        app.save(1, "Mine")
        app.keptWords.writeText("sealed")
        // As far as the app got: the reader had said yes, and one of the two was gone.
        app.scope.cancel()
        File(app.context.filesDir, "signed-out-${app.account.userId}").createNewFile()
        app.context.deleteDatabase(app.database.name)
        use(EditingApp(server = server))
        app.until { app.files.isEmpty() }
    }

    @Test
    fun `an app that ends while a run still writes leaves no file behind either`() {
        app.unlock()
        app.save(1, "Mine")
        server.writing = CompletableDeferred()
        app.notes.conflictSettled()
        app.pass()
        askToSignOut()
        session.confirmSignOut()
        app.pass()
        // The answer never comes: the deletion still waits for it when the process ends.
        assertTrue(app.database.exists())
        app.scope.cancel()
        use(EditingApp(server = MemoryServer(app.account.userId)))
        app.until { app.files.isEmpty() }
    }

    @Test
    fun `the database stays open for an answer that is on its way`() {
        app.unlock()
        app.save(1, "Mine")
        server.writing = CompletableDeferred()
        app.notes.conflictSettled()
        app.pass()
        askToSignOut()
        session.confirmSignOut()
        app.pass()
        assertTrue(app.database.exists())
        server.writing?.complete(Unit)
        app.until { app.files.isEmpty() }
    }

    @Test
    fun `the server's answer is not waited for, and a sign-in waits for the files to go`() {
        val gateway = AccountGateway(app.account)
        app.scope.cancel()
        use(EditingApp(gateway = object : AuthGateway by gateway { override suspend fun signOut() = awaitCancellation() }))
        app.unlock()
        app.save(1, "Mine")
        askToSignOut()
        session.confirmSignOut()
        app.until { app.files.isEmpty() }
        assertSignedOut()
    }

    @Test
    fun `letting go anyway leaves nothing of the account, as Sign out anyway does`() {
        app.unlock()
        app.save(1, "Mine")
        letGo()
        assertEquals(UnsentWork.Notes(1), assertIs<Step.AskUnsent>(session.deletion.state.value.step).work)
        session.deletion.letGoAnyway()
        app.pass()
        assertEquals(1L, app.waiting)
        confirmDeletion()
        assertSignedOut()
        app.until { app.files.isEmpty() }
        assertEquals(emptyList(), server.writes)
    }

    @Test
    fun `letting go with nothing unsent asks nothing and leaves nothing`() {
        server.put(app.rows.note(1, "One"))
        app.unlock()
        letGo()
        assertIs<Step.Confirm>(session.deletion.state.value.step)
        confirmDeletion()
        assertSignedOut()
        app.until { app.files.isEmpty() }
    }

    // Starter notes

    /** An account with no passphrase yet, set up on this phone. */
    private fun setUp(mayEdit: Boolean) {
        val store = app.account.store()
        store.metadata = JsonObject(emptyMap())
        val gateway = AccountGateway(app.account)
        app.scope.cancel()
        use(
            EditingApp(
                mayEdit,
                gateway = object : AuthGateway by gateway {
                    override val metadataReader = store
                    override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
                },
            ),
        )
        app.wait { session.start().join() }
        app.wait { session.signIn("a@example.test", "fake-password").join() }
        assertEquals(Screen.SET_UP, session.state.value.screen)
        session.setup.showSuggestion()
        app.wait { session.setup.useSuggestion().join() }
        val key = checkNotNull(session.setup.state.value.recoveryKey)
        session.setup.confirmRecoveryKey()
        app.wait { session.setup.save(key).join() }
    }

    @Test
    fun `an account that may not edit is set up without starter notes, and no line says there are some`() {
        setUp(mayEdit = false)
        assertFalse(session.writesStarterNotes)
        session.setup.open()
        app.wait { app.library.load().join() }
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(emptyList(), server.writes)
        assertEquals(emptyList(), app.files)
    }

    @Test
    fun `a new account gets the starter notes once, and they are sent`() {
        setUp(mayEdit = true)
        assertTrue(session.writesStarterNotes)
        assertEquals(emptyList(), app.files)
        session.setup.open()
        app.wait { app.library.load().join() }
        assertEquals(setOf<String?>("Welcome to Yidhan", "Things you can type"), app.titles.toSet())
        assertEquals("Welcome to Yidhan", app.shown.notes.single { it.pinned }.opened?.text?.title)
        assertEquals(2, server.notes.size)
        app.until { app.waiting == 0L }

        // The reader deletes them. No later unlock brings them back.
        server.notes.clear()
        app.wait { app.library.load().join() }
        session.lock()
        assertEquals(emptyList(), app.stored { it.queueEntries() })
        assertEquals(LibraryState.Idle, app.library.state.value)
    }

    @Test
    fun `a lock before the first notes are read drops the starter notes' keys`() {
        setUp(mayEdit = true)
        session.setup.open()
        session.lock()
        app.pass()
        assertEquals(emptyList(), app.files)
    }
}
