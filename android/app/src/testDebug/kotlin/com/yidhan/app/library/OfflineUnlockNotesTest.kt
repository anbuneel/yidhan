package com.yidhan.app.library

import android.widget.LinearLayout
import com.yidhan.app.editor.EditorSelfCheck
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.editor.activity
import com.yidhan.app.session.AccountGateway
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.noteId
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnlockNotice
import com.yidhan.core.sync.SyncLine
import com.yidhan.core.vault.FakeKeyRecordStorage
import com.yidhan.core.vault.RecoveryUnlock
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.vaultDerivation
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.cancel
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The notes on this phone after an unlock without a connection, and what becomes of them when it is back. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class OfflineUnlockNotesTest {
    private val account = RecoveryVector.account
    private val stored = account.store()
    private val server = MemoryServer(account.userId)
    private val copy = FakeKeyRecordStorage()
    private val apps = mutableListOf<EditingApp>()
    private val app get() = apps.last()
    private val notes get() = app.notes
    private val first = noteId(1)

    @AfterTest
    fun stop() = apps.forEach { it.scope.cancel() }

    /** The app started, or started again, on this phone. */
    private fun launch() {
        apps.lastOrNull()?.scope?.cancel()
        val gateway = AccountGateway(account, isRemembered = apps.isNotEmpty(), store = stored)
        apps += EditingApp(account = account, server = server, gateway = gateway, keyRecords = copy)
    }

    /** No connection: neither the account nor the notes can be asked for. */
    private fun setOnline(isOnline: Boolean) {
        stored.beforeRead { if (!isOnline) throw AuthGatewayException(AuthGatewayException.Reason.NETWORK) }
        server.isDown = !isOnline
        app.goOnline(isOnline)
    }

    /** Note 1 is on the phone and the server. Then the app is ended, and opened again without a connection. */
    private fun unlockOffline() {
        server.put(LibraryRows(account).note(1, "One", "<p>words</p>"))
        launch()
        app.unlock()
        app.session.lock()
        launch()
        app.isOnline = false
        setOnline(false)
        app.wait { app.session.start().join() }
        notes.enterFront()
        app.unlockAgain()
        assertEquals(Screen.UNLOCKED, app.session.state.value.screen)
    }

    private fun edit(): OpenNote {
        val view = assertIs<NoteView.Editor>(app.wait { notes.read(first) })
        val activity = activity()
        val open = OpenNote(activity, view.note, EditorSelfCheck.COLORS, view.file, notes::held, app.scope)
        activity.setContentView(LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; addView(open.title); addView(open.editor) })
        open.editor.requestFocus()
        notes.showing(open, view)
        return open
    }

    private fun OpenNote.type(words: String) {
        editor.setSelection(editor.length())
        Keyboard(editor).commit(words)
    }

    private fun changePassphraseElsewhere() = app.wait {
        // The other device has a connection.
        stored.beforeRead {}
        val opened = RecoveryUnlock(vaultDerivation).unlock(RecoveryVector.recoveryKeyText, stored.readAccount(), stored)
        assertIs<RecoveryUnlock.Outcome.Opened>(opened).pending.setPassphrase(RecoveryVector.newPassphrase.toCharArray(), stored).wipe()
    }

    private fun contentOnServer(id: LowercaseUuid = first) = server.notes[id]
        ?.let { NoteCipher.read(it.fields, it.id, account.userId, account.master()) }.let { (it as? ReadNote.Opened)?.text?.content }

    private fun send() = app.wait { notes.sendInBackground(account.userId) }

    // The passphrase changed on another device

    @Test
    fun `a passphrase changed on another device locks the notes, and no unsent word is lost`() {
        unlockOffline()
        val open = edit()
        open.type(" saved")
        assertTrue(open.saver.flush())
        // Still only on screen when the connection comes back.
        open.type(" typed")
        assertTrue(open.saver.hasUnsavedWords())
        changePassphraseElsewhere()
        setOnline(true)
        app.until { app.session.state.value.screen == Screen.LOCKED }
        assertEquals(UnlockNotice.Message(UnlockCopy.CHANGED_ELSEWHERE), app.session.state.value.unlockNotice)
        app.pass()
        assertNull(notes.held())
        assertNull(copy.stored)
        assertEquals(LibraryState.Idle, app.library.state.value)

        // They are on this phone, and go out while the vault is locked.
        if (app.waiting > 0) {
            assertTrue(app.sends.isScheduled)
            assertTrue(send())
        }
        assertEquals(0L, app.waiting)
        assertTrue(assertNotNull(contentOnServer()).endsWith(" saved typed</p>"), contentOnServer())

        app.wait { app.session.unlock(RecoveryVector.newPassphrase.toCharArray()).join() }
        app.wait { app.library.load().join() }
        assertEquals(listOf<String?>("One"), app.titles)
    }

    @Test
    fun `the background send that is first to reach the server finds it out too`() {
        unlockOffline()
        val open = edit()
        open.type(" typed")
        notes.leaveFront()
        assertTrue(open.saver.flush())
        changePassphraseElsewhere()
        // Android runs the worker, and nothing else has noticed the connection.
        server.isDown = false
        app.isOnline = true
        send()
        app.pass()
        assertEquals(Screen.LOCKED, app.session.state.value.screen)
        assertNull(copy.stored)
        // This run or the next one sends it.
        assertTrue(send())
        assertTrue(assertNotNull(contentOnServer()).endsWith(" typed</p>"))
    }

    @Test
    fun `while the account cannot be asked about nothing goes out, and later it does by itself`() {
        unlockOffline()
        app.save(1, "Mine")
        // The notes can be reached and the account cannot.
        server.isDown = false
        stored.beforeRead { throw AuthGatewayException(AuthGatewayException.Reason.SERVER) }
        app.goOnline(true)
        app.pass(10.seconds)
        assertFalse(send())
        assertEquals(emptyList(), server.writes)
        assertEquals(1L, app.waiting)
        assertEquals(Screen.UNLOCKED, app.session.state.value.screen)
        stored.beforeRead {}
        app.until {
            app.pass(5.seconds)
            app.waiting == 0L
        }
        assertEquals(listOf("update $first"), server.writes)
        assertEquals(Screen.UNLOCKED, app.session.state.value.screen)
    }

    // Offline

    @Test
    fun `an edit made after an offline unlock is not called synced before it is`() {
        unlockOffline()
        assertEquals(listOf<String?>("One"), app.titles)
        assertEquals(LibraryFailure.OFFLINE, app.shown.refreshFailure)
        assertEquals(SyncLine.Offline, notes.syncLine)
        val open = edit()
        open.type(" typed")
        assertTrue(open.saver.flush())
        app.pass(130.seconds)
        assertFalse(notes.isSynced(open))
        assertEquals(1L, app.waiting)
        assertEquals(emptyList(), server.writes)

        val reads = stored.readCount
        setOnline(true)
        app.until { notes.isSynced(open) }
        assertEquals(listOf("update $first"), server.writes)
        assertTrue(assertNotNull(contentOnServer()).endsWith(" typed</p>"))
        assertEquals(1, stored.readCount - reads)
        assertEquals(Screen.UNLOCKED, app.session.state.value.screen)
    }

    @Test
    fun `it is sent by the background too, with the app in the background or ended`() {
        for (isEnded in listOf(false, true)) {
            unlockOffline()
            app.save(1, "Mine $isEnded")
            notes.leaveFront()
            assertTrue(app.sends.isScheduled)
            assertFalse(send())
            assertEquals(1L, app.waiting)
            if (isEnded) {
                launch()
                app.wait { app.session.start().join() }
            }
            stored.beforeRead {}
            server.isDown = false
            app.isOnline = true
            server.writes.clear()
            assertTrue(send())
            assertEquals(listOf("update $first"), server.writes)
            assertEquals(if (isEnded) Screen.LOCKED else Screen.UNLOCKED, app.session.state.value.screen)
            assertNotNull(copy.stored)
            app.wait { app.session.signOut().join() }
            assertNull(copy.stored)
            apps.last().scope.cancel()
            apps.clear()
        }
    }
}
