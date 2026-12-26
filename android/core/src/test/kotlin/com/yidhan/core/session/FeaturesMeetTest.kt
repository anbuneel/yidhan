package com.yidhan.core.session

import com.yidhan.core.biometric.BiometricItemInfo
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.export.ExportController
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.PulledRows
import com.yidhan.core.search.SearchOutcome
import com.yidhan.core.search.SearchState
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.store.FakeDraft
import com.yidhan.core.store.NoteAutosaver
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.RecordingNoteStore
import com.yidhan.core.store.opened
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.job

private const val CODE = "11111111-2222-4333-8444-555555555555"
private const val NEW_PASSPHRASE = "fake setup passphrase 07"

/**
 * The library, its search, its export and an open note together, over the real session: each has
 * its own tests, and these are about all of them at once.
 */
class FeaturesMeetTest {
    /** Everything that reads the open vault. */
    private inner class Readers(private val harness: SessionHarness, var rows: () -> PulledRows) {
        var pulls = 0
        val library = Library(harness.session, { rows().also { pulls++ } }, harness.scope)
        val exports = ExportController(library, harness.scope, account = null, { error("no backup here") })

        fun assertEmpty(message: String? = null) {
            assertEquals(LibraryState.Idle, library.state.value, message)
            assertEquals(SearchState(), library.search.state.value, message)
            assertNull(library.search.index, message)
            assertEquals(ExportState.Idle, exports.state.value, message)
        }

        /** Asks for the notes in every way there is, as a screen shown too early would. */
        suspend fun assertClosed(message: String) {
            assertNull(harness.heldKeys, message)
            library.start()
            library.load().join()
            library.search.setQuery("fake")
            assertNull(exports.prepare(ExportFormat.JSON), message)
            assertEmpty(message)
            assertEquals(0, pulls, message)
        }

        /** The notes, with a search and an export of them. */
        suspend fun fill() {
            library.load().join()
            library.search.setQuery("fake")
            harness.quiet()
            assertIs<SearchOutcome.Ranked>(library.search.state.value.outcome)
            exports.prepare(ExportFormat.JSON)?.join()
            assertIs<ExportState.Ready>(exports.state.value)
        }
    }

    /** Also waits for what the running work starts: an index that is ready starts a search. */
    private suspend fun SessionHarness.quiet() {
        while (scope.coroutineContext.job.children.any { it.isActive }) settled()
    }

    private fun SessionHarness.readers(rows: () -> PulledRows = { PulledRows(emptyList()) }) = Readers(this, rows)

    // Every way out

    @Test
    fun `every way out clears the notes, the search and the export, and saves the open note first, in one call`() {
        val rows = LibraryRows(migrated).two()
        for ((name, end, leave) in waysOut) sessionTest {
            val readers = readers { rows }
            unlocked(migrated)
            readers.fill()
            val row = rows.notes.first()
            val note = assertIs<NoteForEditing.Opening.Editable>(NoteForEditing.open(row.fields, row.id, assertNotNull(session.keyHolder.held))).note
            val store = RecordingNoteStore(migrated.userId)
            val draft = FakeDraft(note)
            val saver = NoteAutosaver(note, draft, store, { session.keyHolder.held }, scope)
            draft.onEdit = saver::edited
            session.keyHolder.observeBeforeClear { saver.close() }
            draft.compose("<p>The last word</p>")
            val key = assertNotNull(heldKeys)

            leave()
            readers.assertEmpty(name)
            assertEquals(end, screen, name)
            assertTrue(key.isWiped, name)
            assertEquals("<p>The last word</p>", store.writes.single().opened(migrated.master()).content, name)

            // Nothing that was running, and nothing typed late, brings any of it back.
            draft.type("<p>Too late</p>")
            quiet()
            readers.assertEmpty(name)
            assertEquals(1, store.writes.size, name)
        }
    }

    @Test
    fun `a refresh, an index and an export still running at any way out are all dropped`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val readers = readers { LibraryRows(migrated).two() }
            unlocked(migrated)
            readers.library.load().join()
            // The first load's index is not waited for.
            readers.library.search.setQuery("fake")
            readers.exports.prepare(ExportFormat.JSON)
            readers.library.load()
            leave()
            readers.assertEmpty(name)
            quiet()
            readers.assertEmpty(name)
        }
    }

    @Test
    fun `an error in one open note's last save keeps neither the key nor the notes`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val readers = readers { LibraryRows(migrated).two() }
            unlocked(migrated)
            readers.fill()
            session.keyHolder.observeBeforeClear { error("A save that broke") }
            val key = assertNotNull(heldKeys)
            assertEquals("A save that broke", runCatching { leave() }.exceptionOrNull()?.message, name)
            assertTrue(key.isWiped, name)
            assertNull(heldKeys, name)
            readers.assertEmpty(name)
        }
    }

    @Test
    fun `a refresh that finds a plaintext note clears the search and the export with the notes`() = sessionTest {
        val rows = LibraryRows(migrated)
        val readers = readers { rows.two() }
        unlocked(migrated)
        readers.fill()
        readers.rows = { PulledRows(rows.two().notes + rows.plaintext(3)) }
        readers.library.load().join()
        settled()
        assertEquals(LibraryState.Failed(LibraryFailure.UNSAFE_DATA), readers.library.state.value)
        assertEquals(SearchState(), readers.library.search.state.value)
        assertNull(readers.library.search.index)
        assertEquals(ExportState.Idle, readers.exports.state.value)
    }

    // Every way in

    /** [enter] calls its argument at each step before the vault may open, and ends with it open. */
    private fun wayIn(name: String, account: AccountVector, enter: suspend SessionHarness.(closed: suspend (step: String) -> Unit) -> Unit) = sessionTest(account) {
        val readers = readers()
        enter { step -> readers.assertClosed("$name: $step") }
        assertEquals(Screen.UNLOCKED, screen, name)
        assertNotNull(heldKeys, name)
        readers.library.load().join()
        assertIs<LibraryState.Loaded>(readers.library.state.value, name)
    }

    /** Waits for the keys to exist, and looks before the session gets them. */
    private suspend fun SessionHarness.unlockSlowly(passphrase: String, closed: suspend (String) -> Unit) {
        beforeResult = { closed("unlocking") }
        session.unlock(passphrase.toCharArray()).join()
    }

    /** The app starts with a sign-in and a fingerprint key from before. A start with no sign-in deletes the key. */
    private suspend fun SessionHarness.startWithFingerprint(account: AccountVector, keys: MasterKey = account.master()) {
        biometrics.plant(keys, BiometricItemInfo.of(keys, account.account) ?: BiometricItemInfo(account.userId, 1))
        gateway.remember(account)
        session.start().join()
        assertTrue(biometrics.hasItem(account.userId))
    }

    @Test
    fun `an email sign-in and a passphrase`() = wayIn("email", migrated) { closed ->
        session.start().join()
        closed("signed out")
        session.signIn(migrated.name, "fake-password").join()
        closed("locked")
        wrongPassphrase()
        closed("a wrong passphrase")
        unlockSlowly(migrated.passphrase, closed)
    }

    @Test
    fun `a Google sign-in and a passphrase`() = wayIn("browser", migrated) { closed ->
        gateway.codes[CODE] = migrated.name
        gateway.beforeExchange = { closed("exchanging the code") }
        session.start().join()
        session.signIn(OAuthProvider.GOOGLE) { true }.join()
        closed("in the browser")
        session.handleSignInCallback("${OAuthCallback.URL}?code=$CODE").join()
        session.returnedToApp()
        assertEquals(Screen.LOCKED, screen)
        closed("locked")
        unlockSlowly(migrated.passphrase, closed)
    }

    @Test
    fun `a stored sign-in and a passphrase`() = wayIn("stored", migrated) { closed ->
        gateway.remember(migrated)
        session.start().join()
        assertEquals(Screen.LOCKED, screen)
        closed("locked")
        unlockSlowly(migrated.passphrase, closed)
    }

    @Test
    fun `a stored sign-in and a fingerprint`() = wayIn("fingerprint", migrated) { closed ->
        startWithFingerprint(migrated)
        closed("locked")
        biometrics.duringPrompt = { closed("the prompt is up") }
        gateway.beforeRead = { closed("matched, and the account is read") }
        session.startBiometricsIfDue()
        settled()
        assertEquals(1, biometrics.prompts)
    }

    @Test
    fun `a recovery key, which no fingerprint cuts short`() = wayIn("recovery", RecoveryVector.account) { closed ->
        startWithFingerprint(RecoveryVector.account)
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        assertEquals(Screen.NEW_PASSPHRASE, screen)
        closed("waiting for a new passphrase")
        session.startBiometricsIfDue()
        session.unlockWithBiometrics().join()
        session.didEnterBackground()
        session.didBecomeActive()
        session.startBiometricsIfDue()
        settled()
        assertEquals(0, biometrics.prompts)
        gateway.beforeWrite = { closed("saving the new passphrase") }
        val typed = { RecoveryVector.newPassphrase.toCharArray() }
        session.saveNewPassphrase(typed(), typed()).join()
        // Out of date with the new passphrase.
        assertTrue(biometrics.isEmpty)
    }

    @Test
    fun `account setup, which no fingerprint cuts short`() {
        val account = webAccount("no-salt")
        wayIn("setup", account) { closed ->
            startWithFingerprint(account, migrated.master())
            val setup = session.setup
            val step = { setup.state.value.step }
            suspend fun closedHere() {
                assertEquals(Screen.SET_UP, screen)
                session.startBiometricsIfDue()
                session.unlockWithBiometrics().join()
                assertEquals(0, biometrics.prompts)
                closed("${step()}")
            }
            closedHere()
            setup.usePassphrase(NEW_PASSPHRASE.toCharArray(), NEW_PASSPHRASE.toCharArray()).join()
            closedHere()
            // The setup empties its own copy once it is saved.
            val recoveryKey = assertNotNull(setup.state.value.recoveryKey)
            setup.confirmRecoveryKey()
            closedHere()
            gateway.beforeWrite = { closed("saving the setup") }
            setup.save(recoveryKey).join()
            assertEquals(SetupState.Step.DONE, step())
            closedHere()
            setup.open()
        }
    }

    @Test
    fun `an account set up on another device meanwhile, and its passphrase`() {
        val account = webAccount("no-salt")
        wayIn("set up elsewhere", account) { closed ->
            signedIn(account)
            session.setup.usePassphrase(NEW_PASSPHRASE.toCharArray(), NEW_PASSPHRASE.toCharArray()).join()
            val recoveryKey = assertNotNull(session.setup.state.value.recoveryKey)
            session.setup.confirmRecoveryKey()
            gateway.store(account.name).metadata = migrated.metadata
            session.setup.save(recoveryKey).join()
            assertEquals(Screen.LOCKED, screen)
            closed("locked")
            unlockSlowly(migrated.passphrase, closed)
        }
    }

    @Test
    fun `a match that comes after the account turned out to need setup opens nothing`() {
        val account = webAccount("no-salt")
        sessionTest(account) {
            val readers = readers()
            val gate = Gate()
            biometrics.duringPrompt = gate::pass
            // The unlock screen shows for a moment, while the account is read.
            gateway.beforeRead = { if (it == 1) session.startBiometricsIfDue() }
            startWithFingerprint(account, migrated.master())
            gate.untilArrived()
            assertEquals(Screen.SET_UP, screen)
            gate.open()
            settled()
            assertEquals(Screen.SET_UP, screen)
            assertTrue(biometrics.opened.single().isWiped)
            readers.assertClosed("setup")
        }
    }
}
