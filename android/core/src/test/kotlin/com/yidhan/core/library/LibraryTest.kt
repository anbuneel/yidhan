package com.yidhan.core.library

import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.Gate
import com.yidhan.core.session.SessionHarness
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.migrated
import com.yidhan.core.session.otherUser
import com.yidhan.core.session.sessionTest
import com.yidhan.core.session.someoneElse
import com.yidhan.core.session.waysOut
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.VaultProcedureException
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield

/** The library over the real session and the real cipher. Where it should not fire comes first. */
class LibraryTest {
    private val rows = LibraryRows(migrated)

    /** What each pull answers, in order; the last one stays. */
    private var answers = ArrayDeque<() -> PulledRows>(listOf({ rows.two() }))
    private var beforeAnswer: suspend () -> Unit = {}
    private val pulledFor = mutableListOf<Any>()

    private fun answer(vararg next: () -> PulledRows) {
        answers = ArrayDeque(next.toList())
    }

    private fun failing(reason: AuthGatewayException.Reason): () -> PulledRows = { throw AuthGatewayException(reason) }

    private suspend fun SessionHarness.library() = Library(
        session,
        { userId ->
            pulledFor += userId
            val answer = if (answers.size > 1) answers.removeFirst() else answers.first()
            // Ignores cancelling, as a request already answered does.
            withContext(NonCancellable) { beforeAnswer() }
            answer()
        },
        CoroutineScope(currentCoroutineContext()),
    )

    private suspend fun SessionHarness.loaded(account: AccountVector = migrated): Library {
        val library = library()
        unlocked(account)
        library.load().join()
        return library
    }

    private val Library.shown get() = assertIs<LibraryState.Loaded>(state.value)
    private val Library.titles get() = shown.notes.map { it.opened?.text?.title }

    // Leaving the unlocked state

    @Test
    fun `every way out clears the notes in the same call`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val library = loaded()
            library.open(noteId(1))
            assertNotNull(library.shown.open)
            leave()
            assertEquals(LibraryState.Idle, library.state.value, name)
            library.open(noteId(1))
            library.close()
            assertEquals(LibraryState.Idle, library.state.value, name)
        }
    }

    @Test
    fun `a pull that returns after any way out is dropped`() {
        val late = listOf<() -> PulledRows>({ rows.two() }, failing(AuthGatewayException.Reason.NETWORK), failing(AuthGatewayException.Reason.SESSION_REJECTED))
        for ((name, _, leave) in waysOut) for (reply in late) sessionTest {
            answer(reply)
            val gate = Gate()
            beforeAnswer = gate::pass
            val library = library()
            unlocked(migrated)
            val load = library.load()
            gate.untilArrived()
            leave()
            val screen = screen
            gate.open()
            load.join()
            assertEquals(LibraryState.Idle, library.state.value, name)
            assertEquals(screen, this.screen, name)
        }
    }

    @Test
    fun `a lock between the pull and the decryption shows nothing`() = sessionTest {
        // The answer comes on another thread, so the loop below can miss what it sees first.
        val seen = CopyOnWriteArrayList<LibraryState>()
        val library = library()
        answer({
            seen += library.state.value
            rows.two().also { session.lock() }
        })
        unlocked(migrated)
        val load = library.load()
        while (load.isActive) {
            seen += library.state.value
            yield()
        }
        seen += library.state.value
        assertEquals(setOf(LibraryState.Loading, LibraryState.Idle), seen.toSet())
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `a late pull reaches neither the next user nor the next unlock`() = sessionTest(migrated, otherUser) {
        answer(failing(AuthGatewayException.Reason.SESSION_REJECTED), { rows.two() })
        val gate = Gate()
        beforeAnswer = gate::pass
        val library = library()
        unlocked(migrated)
        val late = library.load()
        gate.untilArrived()
        beforeAnswer = {}
        session.signOut().join()
        session.signIn(otherUser.name, "fake-password").join()
        session.signOut().join()
        unlocked(migrated)
        library.load().join()
        gate.open()
        late.join()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(2, library.shown.notes.size)
        assertEquals(listOf<Any>(migrated.userId, migrated.userId), pulledFor)
    }

    @Test
    fun `nothing is pulled while locked, twice at once, or again after a turn of the phone`() = sessionTest {
        val library = library()
        signedIn(migrated)
        library.load().join()
        assertEquals(LibraryState.Idle, library.state.value)
        session.unlock(migrated.passphrase.toCharArray()).join()
        val gate = Gate()
        beforeAnswer = gate::pass
        library.start()
        val running = library.load()
        gate.untilArrived()
        assertEquals(LibraryState.Loading, library.state.value)
        library.start()
        gate.open()
        running.join()
        library.start()
        assertEquals(1, pulledFor.size)
    }

    @Test
    fun `a recovery key alone loads nothing, and the notes come once the new passphrase is saved`() = sessionTest(RecoveryVector.account) {
        answer({ LibraryRows(RecoveryVector.account).two() })
        val library = library()
        signedIn(RecoveryVector.account)
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        assertEquals(Screen.NEW_PASSPHRASE, screen)
        library.start()
        library.load().join()
        assertEquals(LibraryState.Idle, library.state.value)
        assertEquals(emptyList(), pulledFor)

        session.saveNewPassphrase(RecoveryVector.newPassphrase.toCharArray(), RecoveryVector.newPassphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        library.load().join()
        assertEquals(listOf<String?>("First fake note", "Second fake note"), library.titles)
    }

    // Encrypted reads fail closed

    @Test
    fun `one row that is plaintext, someone else's or not, fails the whole read`() {
        val bad = listOf(
            rows.plaintext(3),
            rows.plaintext(3, deletedAt = "2026-12-10T00:00:00+00:00"),
            rows.plaintext(3).copy(userId = someoneElse.value),
            // Encrypted, with a title left in the plaintext column.
            rows.note(3, "Half").run { copy(fields = fields.copy(title = "Half")) },
        )
        for (row in bad) sessionTest {
            answer({ rows.two() }, { PulledRows(rows.two().notes + row) })
            val library = loaded()
            assertEquals(2, library.shown.notes.size)
            library.open(noteId(1))
            library.load().join()
            // The list from before goes too, and the open note with it.
            assertEquals(LibraryState.Failed(LibraryFailure.UNSAFE_DATA), library.state.value)
        }
    }

    @Test
    fun `a row that does not open is a locked note that never opens, and the rest show`() {
        val foreign = rows.note(3, "Not yours").copy(userId = someoneElse.value)
        val unowned = rows.note(3, "Nobody's").copy(userId = null)
        val newer = rows.note(3, "Newer format").run { copy(fields = fields.copy(encryptionVersion = 2)) }
        for (row in listOf(rows.corrupted(3), rows.note(3, "Swapped", sealedFor = 4), foreign, unowned, newer)) sessionTest {
            answer({ PulledRows(rows.two().notes + row) })
            val library = loaded()
            assertEquals(listOf("First fake note", "Second fake note", null), library.titles)
            library.open(noteId(3))
            assertNull(library.shown.open)
            library.open(noteId(2))
            assertEquals("Second fake note", library.shown.open?.opened?.text?.title)
        }
    }

    @Test
    fun `an open note closes when a refresh finds it locked or gone, and stays open otherwise`() = sessionTest {
        answer({ rows.two() }, { PulledRows(listOf(rows.note(1, "Edited"))) }, { PulledRows(listOf(rows.corrupted(1))) })
        val library = loaded()
        library.open(noteId(1))
        library.load().join()
        assertEquals("Edited", library.shown.open?.opened?.text?.title)
        library.load().join()
        assertNull(library.shown.open)
        assertEquals(listOf<String?>(null), library.titles)
    }

    @Test
    fun `a note closed while a refresh runs stays closed`() = sessionTest {
        val library = loaded()
        library.open(noteId(1))
        val gate = Gate()
        beforeAnswer = gate::pass
        val refresh = library.load()
        gate.untilArrived()
        assertTrue(library.shown.isRefreshing)
        library.close()
        gate.open()
        refresh.join()
        assertNull(library.shown.open)
        assertFalse(library.shown.isRefreshing)
    }

    @Test
    fun `a note in the trash does not appear, and trash alone is an empty library`() = sessionTest {
        val faded = rows.note(3, "Faded", deletedAt = "2026-10-01T00:00:00+00:00")
        answer({ PulledRows(rows.two().notes + faded) }, { PulledRows(listOf(faded)) })
        val library = loaded()
        assertEquals(listOf<String?>("First fake note", "Second fake note"), library.titles)
        library.load().join()
        assertEquals(LibraryState.Loaded(emptyList()), library.state.value)
    }

    // Errors

    @Test
    fun `a failed first load says why, and trying again works`() = sessionTest {
        answer(
            failing(AuthGatewayException.Reason.NETWORK),
            failing(AuthGatewayException.Reason.SERVER),
            { throw VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED) },
            { throw MalformedRowException() },
            { rows.two() },
        )
        val library = loaded()
        for (failure in listOf(LibraryFailure.OFFLINE, LibraryFailure.SERVER, LibraryFailure.SERVER, LibraryFailure.UNSAFE_DATA)) {
            assertEquals(LibraryState.Failed(failure), library.state.value)
            library.load().join()
        }
        assertEquals(2, library.shown.notes.size)
    }

    @Test
    fun `a failed refresh keeps the last whole list and the open note, and says so`() = sessionTest {
        answer({ rows.two() }, failing(AuthGatewayException.Reason.NETWORK), { rows.two() })
        val library = loaded()
        library.open(noteId(1))
        library.load().join()
        assertEquals(LibraryFailure.OFFLINE, library.shown.refreshFailure)
        assertEquals(2, library.shown.notes.size)
        assertNotNull(library.shown.open)
        assertFalse(library.shown.isRefreshing)
        library.load().join()
        assertNull(library.shown.refreshFailure)
    }

    @Test
    fun `a session the server ended signs out and clears`() = sessionTest {
        answer({ rows.two() }, failing(AuthGatewayException.Reason.SESSION_REJECTED))
        val library = loaded()
        library.load().join()
        assertEquals(Screen.SIGN_IN, screen)
        assertNull(heldKeys)
        assertEquals(LibraryState.Idle, library.state.value)
    }

    @Test
    fun `nothing prints a note`() = sessionTest {
        val library = loaded()
        library.open(noteId(1))
        assertFalse("fake note" in library.state.value.toString())
        assertFalse("plaintext" in rows.plaintext(1).toString())
    }
}
