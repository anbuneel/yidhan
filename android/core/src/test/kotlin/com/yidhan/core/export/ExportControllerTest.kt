package com.yidhan.core.export

import com.yidhan.core.backup.BackupException
import com.yidhan.core.backup.BackupWriter
import com.yidhan.core.backup.EncryptedBackup
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.PulledRows
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.SessionHarness
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.migrated
import com.yidhan.core.session.sessionTest
import com.yidhan.core.session.waysOut
import com.yidhan.core.vault.PassphrasePolicyException
import java.time.Instant
import java.util.concurrent.CountDownLatch
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.withContext

/** The export over the real session and library. Where it should not fire comes first. */
class ExportControllerTest {
    private val rows = LibraryRows(migrated)
    private var answer: () -> PulledRows = { rows.two() }

    private suspend fun SessionHarness.library() = Library(session, { answer() }, CoroutineScope(currentCoroutineContext()))
        .also {
            unlocked(migrated)
            it.load().join()
        }

    private val details = AccountExportDetails("Fake Name", "a@example.test", emptyList(), listOf(AccountLetter("n", "t", null, "2026-12-01T00:00:00+00:00")))
    private var backups: suspend () -> BackupWriter = { BackupWriter(testEngine) }
    private val reads = mutableListOf<LowercaseUuid>()
    private var read: suspend () -> AccountExportDetails = { details }

    private suspend fun controller(library: Library, build: ExportBuilder? = null): ExportController {
        val scope = CoroutineScope(currentCoroutineContext())
        val reader = AccountExportReader { user ->
            reads += user
            read()
        }
        return if (build == null) ExportController(library, scope, reader, backups) else ExportController(library, scope, reader, backups, build = build)
    }

    private fun jsonOnly(change: (LibraryExport) -> LibraryExport): ExportBuilder =
        { _, notes, _, time, check -> change(LibraryExporter.export(notes, time, checkCancelled = check)) }

    private val ExportController.ready get() = assertIs<ExportState.Ready>(state.value)

    @Test
    fun `every way out drops the files in the same call`() {
        for (format in ExportFormat.PLAIN) for ((name, _, leave) in waysOut) sessionTest {
            val exports = controller(library())
            exports.prepare(format)?.join()
            val file = exports.ready.export.files.single()
            leave()
            assertEquals(ExportState.Idle, exports.state.value, name)
            // A save that ends after the lock brings nothing back, and nothing can be exported.
            exports.saveEnded(file, true)
            assertNull(exports.prepare(format))
            assertEquals(ExportState.Idle, exports.state.value, name)
        }
    }

    @Test
    fun `an export still being built at any way out is dropped`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val library = library()
            val started = CountDownLatch(1)
            val finish = CountDownLatch(1)
            val exports = controller(library, jsonOnly {
                started.countDown()
                finish.await()
                it
            })
            val run = exports.prepare(ExportFormat.JSON)
            withContext(Dispatchers.IO) { started.await() }
            assertEquals(ExportState.Preparing(ExportFormat.JSON), exports.state.value)
            leave()
            finish.countDown()
            run?.join()
            assertEquals(ExportState.Idle, exports.state.value, name)
        }
    }

    /** Typed once for each use, because the screen empties it. */
    private fun typed() = "fake Backup words 12".toCharArray()

    @Test
    fun `a weak passphrase makes no backup, and stops nothing`() = sessionTest {
        val exports = controller(library())
        exports.prepare(ExportFormat.JSON)?.join()
        val before = exports.ready
        for (weak in listOf("", "short", "onlylowercaseletters")) {
            assertFailsWith<PassphrasePolicyException> { exports.backUp(weak.toCharArray()) }
        }
        assertEquals(before, exports.state.value)
    }

    @Test
    fun `every way out stops a backup that runs, before it has begun and in Argon2id, and holds nothing`() {
        for ((name, _, leave) in waysOut) sessionTest {
            var derivations = 0
            val started = CountDownLatch(1)
            val goOn = CountDownLatch(1)
            backups = {
                BackupWriter { passphrase, salt, parameters, length ->
                    derivations++
                    started.countDown()
                    goOn.await()
                    testEngine.derive(passphrase, salt, parameters, length)
                }
            }
            val exports = controller(library())
            val running = assertNotNull(exports.backUp(typed()))
            withContext(Dispatchers.IO) { started.await() }
            leave()
            assertEquals(ExportState.Idle, exports.state.value, name)
            goOn.countDown()
            running.join()
            assertEquals(ExportState.Idle, exports.state.value, name)
            assertNull(exports.backUp(typed()), name)
            assertEquals(1, derivations, name)
        }
    }

    @Test
    fun `a backup is sealed, opens with its passphrase only, and goes with a lock`() = sessionTest {
        val exports = controller(library())
        val passphrase = typed()
        val making = assertNotNull(exports.backUp(passphrase))
        // The screen empties it at once. The backup has its own copy.
        passphrase.fill('x')
        making.join()
        val file = exports.ready.export.files.single()
        assertEquals(ExportFormat.ENCRYPTED_BACKUP, exports.ready.format)
        assertTrue(file.name.endsWith(".yidhan"))
        val text = file.bytes().decodeToString()
        for (word in listOf("First fake note", "exportedAt", String(typed()))) assertFalse(word in text)
        assertEquals("That passphrase did not open this backup.", assertFailsWith<BackupException> { EncryptedBackup(testEngine).open(file.bytes(), passphrase) }.message)
        assertTrue("First fake note" in EncryptedBackup(testEngine).open(file.bytes(), typed()).decodeToString())
        // Nobody was asked for the account's email.
        assertEquals(emptyList(), reads)
        session.lock()
        assertEquals(ExportState.Idle, exports.state.value)
    }

    @Test
    fun `a backup that cannot be made says so`() = sessionTest {
        backups = { BackupWriter { _, _, _, _ -> throw OutOfMemoryError() } }
        val exports = controller(library())
        exports.backUp(typed())?.join()
        assertEquals(ExportState.Failed(ExportFormat.ENCRYPTED_BACKUP), exports.state.value)
    }

    @Test
    fun `a read that fails closed drops the files, and a refresh keeps them`() = sessionTest {
        val library = library()
        val exports = controller(library)
        exports.prepare(ExportFormat.JSON)?.join()
        library.load().join()
        assertEquals(2, exports.ready.export.noteCount)
        answer = { PulledRows(listOf(rows.plaintext(3))) }
        library.load().join()
        assertIs<LibraryState.Failed>(library.state.value)
        assertEquals(ExportState.Idle, exports.state.value)
        // Asked again with no notes to show, it says so rather than nothing.
        assertNull(exports.prepare(ExportFormat.JSON))
        assertEquals(ExportState.Failed(ExportFormat.JSON), exports.state.value)
    }

    @Test
    fun `a full backup still reading the server at any way out is cancelled there`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val library = library()
            val started = CompletableDeferred<Unit>()
            var wasCancelled = false
            read = {
                started.complete(Unit)
                try {
                    awaitCancellation()
                } finally {
                    wasCancelled = true
                }
            }
            val exports = controller(library)
            val run = exports.prepare(ExportFormat.FULL_BACKUP)
            started.await()
            leave()
            run?.join()
            assertTrue(wasCancelled, name)
            assertEquals(ExportState.Idle, exports.state.value, name)
        }
    }

    @Test
    fun `a full backup whose read fails makes no file`() = sessionTest {
        val exports = controller(library())
        for ((error, isOffline) in listOf(
            AuthGatewayException(AuthGatewayException.Reason.NETWORK) to true,
            AuthGatewayException(AuthGatewayException.Reason.SERVER) to false,
            IllegalStateException() to false,
        )) {
            read = { throw error }
            exports.prepare(ExportFormat.FULL_BACKUP)?.join()
            assertEquals(ExportState.Failed(ExportFormat.FULL_BACKUP, isOffline), exports.state.value)
        }
    }

    @Test
    fun `a full backup that finds the sign-in over makes no file, and the reader is signed out`() = sessionTest {
        val library = library()
        val exports = controller(library)
        val over = AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED)
        read = { throw over }
        answer = { throw over }
        exports.prepare(ExportFormat.FULL_BACKUP)?.join()
        library.load().join()
        assertEquals(ExportState.Idle, exports.state.value)
        assertEquals(Screen.SIGN_IN, screen)
    }

    @Test
    fun `only a full backup reads the server, for the user whose notes are open`() = sessionTest {
        val exports = controller(library())
        exports.prepare(ExportFormat.JSON)?.join()
        exports.prepare(ExportFormat.MARKDOWN)?.join()
        assertEquals("text/markdown", exports.ready.export.files.single().mimeType)
        assertEquals(emptyList(), reads)
        exports.prepare(ExportFormat.FULL_BACKUP)?.join()
        assertEquals(listOf(migrated.userId), reads)
        assertEquals(ExportFormat.FULL_BACKUP, exports.ready.format)
        assertTrue("a@example.test" in exports.ready.export.files.single().bytes().decodeToString())
    }

    @Test
    fun `a new export takes the place of one that is running`() = sessionTest {
        read = { awaitCancellation() }
        val exports = controller(library())
        val backup = exports.prepare(ExportFormat.FULL_BACKUP)
        exports.prepare(ExportFormat.MARKDOWN)?.join()
        backup?.join()
        assertEquals(ExportFormat.MARKDOWN, exports.ready.format)
    }

    @Test
    fun `a failed build says so, and holds nothing`() = sessionTest {
        val exports = controller(library(), jsonOnly { error("no") })
        exports.prepare(ExportFormat.JSON)?.join()
        assertEquals(ExportState.Failed(ExportFormat.JSON), exports.state.value)
    }

    @Test
    fun `saves are counted for this export's own files only`() = sessionTest {
        val exports = controller(library())
        exports.prepare(ExportFormat.JSON)?.join()
        val old = exports.ready.export.files.single()
        exports.saveEnded(old, false)
        assertTrue(exports.ready.saveFailed)
        exports.saveEnded(old, true)
        assertEquals(setOf(old), exports.ready.saved)
        assertFalse(exports.ready.saveFailed)
        exports.prepare(ExportFormat.JSON)?.join()
        exports.saveEnded(old, true)
        assertEquals(emptySet(), exports.ready.saved)
    }

    @Test
    fun `the library's dates and tag colours reach the file`() = sessionTest {
        val exports = controller(library())
        exports.prepare(ExportFormat.JSON)?.join()
        val text = exports.ready.export.files.single().bytes().decodeToString()
        assertTrue("\"createdAt\": \"2026-12-01T09:00:00.000Z\"" in text, text)
        assertTrue("\"updatedAt\": \"${Instant.parse("2026-12-13T09:00:00.123Z")}\"" in text, text)
    }
}
