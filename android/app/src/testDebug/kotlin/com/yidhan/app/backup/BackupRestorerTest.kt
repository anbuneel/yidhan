package com.yidhan.app.backup

import android.net.Uri
import com.yidhan.app.library.EditingApp
import com.yidhan.app.settings.FakeDocuments
import com.yidhan.core.backup.BackupCopy
import com.yidhan.core.backup.BackupException.Reason
import com.yidhan.core.backup.BackupWriter
import com.yidhan.core.backup.EncryptedBackup
import com.yidhan.core.crypto.Argon2Engine
import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.unhex
import com.yidhan.core.export.ExportController
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.noteId
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.store.RestoreResult
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.time.Instant
import java.util.concurrent.CountDownLatch
import kotlin.coroutines.CoroutineContext
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import org.junit.Rule
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog

/** A restore over the real session, store and sync, with a server in memory. Where nothing may be written comes first. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class BackupRestorerTest {
    @get:Rule
    val folder = TemporaryFolder()

    /** As Argon2id, a passphrase gives its own key. It waits for [holding]. */
    private var holding: CountDownLatch? = null
    private val quick = Argon2Engine { passphrase, salt, _, _ ->
        holding?.await()
        MessageDigest.getInstance("SHA-256").digest(passphrase + salt)
    }
    private var engine = quick

    /** Work off the main thread waits for it. Without it that work can be done before the test's next line. */
    private var holdingWork: CountDownLatch? = null
    private val work = object : CoroutineDispatcher() {
        override fun dispatch(context: CoroutineContext, block: Runnable) {
            val held = holdingWork
            Dispatchers.IO.dispatch(context) {
                held?.await()
                block.run()
            }
        }
    }
    private var app = EditingApp()
    private var restorer = restorerOf(app)

    private fun restorerOf(app: EditingApp, now: () -> Instant = Instant::now) =
        BackupRestorer(app.context.contentResolver, app.library, app.notes, app.scope, { EncryptedBackup(engine) }, work, now)

    @BeforeTest
    fun start() {
        FakeDocuments.folder = folder.root
        Robolectric.buildContentProvider(FakeDocuments::class.java).create(FakeDocuments.AUTHORITY)
    }

    @AfterTest
    fun stop() {
        holding?.countDown()
        holdingWork?.countDown()
        app.scope.cancel()
    }

    private fun note(title: String, extra: String = "") =
        """{"title":"$title","content":"<p>Words of $title</p>","createdAt":"2026-03-01T08:00:00.123Z","updatedAt":"2026-04-01T08:00:00.456Z"$extra}"""

    private fun payload(vararg notes: String, tags: String = "") = """{"version":2,"notes":[${notes.joinToString()}],"tags":[$tags]}"""

    private fun sealed(payload: String) = runBlocking { EncryptedBackup(quick).create(payload.toByteArray(), PASSPHRASE.toCharArray()) }

    private fun place(bytes: ByteArray): Uri {
        File(folder.root, "a.yidhan").writeBytes(bytes)
        return Uri.parse("content://${FakeDocuments.AUTHORITY}/document/a.yidhan")
    }

    private fun pick(bytes: ByteArray) {
        restorer.asking()
        restorer.picked(place(bytes))?.let { app.wait { it.join() } }
    }

    private fun open(passphrase: String = PASSPHRASE) = restorer.open(passphrase.toCharArray())?.let { app.wait { it.join() } }

    private fun confirm() = restorer.confirm()?.let { app.wait { it.join() } }

    private val state get() = restorer.state.value

    private fun restore(bytes: ByteArray): RestoreResult {
        pick(bytes)
        open()
        assertIs<RestoreState.Review>(state)
        confirm()
        return assertIs<RestoreState.Done>(state).result.also { restorer.cancel() }
    }

    /** The titles on this device, and how much waits to be sent. */
    private fun here() = app.stored { store ->
        app.titles.filterNotNull().sorted() to store.queueEntries().map { it.entityId }
    }

    private fun assertNothingWritten(message: String? = null) {
        app.pass()
        assertEquals(emptyList(), app.server.writes, message)
        assertEquals(1, app.server.notes.size, message)
        app.stored { store ->
            assertEquals(emptyList(), store.queueEntries(), message)
            assertEquals(emptyList(), store.tags(), message)
        }
    }

    private fun unlock() {
        app.server.put(app.rows.note(1, "Here"))
        app.unlock()
    }

    // Where it should not fire

    @Test
    fun `an account that may not edit cannot restore, and its file is not even read`() {
        app.scope.cancel()
        app = EditingApp(mayEdit = false)
        restorer = restorerOf(app)
        app.unlock()
        assertFalse(restorer.isFor(app.account.userId))
        restorer.asking()
        assertNull(restorer.picked(Uri.parse("content://nowhere/file")))
        assertEquals(RestoreState.Idle, state)
        assertFalse(app.database.exists())
    }

    @Test
    fun `a file that cannot be a backup is refused before a passphrase is asked for`() {
        unlock()
        val whole = sealed(payload(note("A")))
        val text = whole.decodeToString()
        val refused = mapOf(
            "a photo" to (byteArrayOf(-1, -40, -1) to Reason.NotABackup.text),
            "nothing" to (ByteArray(0) to Reason.NotABackup.text),
            // The app's own plain export. Its notes are not encrypted.
            "a plaintext export" to (payload(note("A")).toByteArray() to Reason.NotABackup.text),
            "half a file" to (whole.copyOf(whole.size / 2) to Reason.Damaged().text),
            "a newer one" to (text.replace("\"formatVersion\": 1", "\"formatVersion\": 2").toByteArray() to Reason.NewerVersion.text),
            "one for two lanes" to (text.replace("\"parallelism\": 1", "\"parallelism\": 2").toByteArray() to Reason.UnsupportedParallelism(2).text),
            "one over 10 MB" to ((text + " ".repeat(10 * 1024 * 1024)).toByteArray() to BackupCopy.TOO_LARGE),
        )
        for ((name, case) in refused) {
            pick(case.first)
            assertEquals(RestoreState.Failed(case.second), state, name)
            assertNull(restorer.open(PASSPHRASE.toCharArray()), name)
            assertNull(restorer.confirm(), name)
        }
        restorer.asking()
        app.wait { restorer.picked(Uri.parse("content://${FakeDocuments.AUTHORITY}/document/gone.yidhan"))!!.join() }
        assertEquals(RestoreState.Failed(BackupCopy.UNREADABLE), state)
        // Going back from the file screen says nothing.
        restorer.asking()
        restorer.picked(null)
        assertEquals(RestoreState.Idle, state)
        assertNothingWritten()
    }

    @Test
    fun `a wrong passphrase or a changed byte opens nothing and asks again`() {
        unlock()
        val file = sealed(payload(note("A")))
        pick(file)
        assertEquals(RestoreState.NeedsPassphrase("a.yidhan"), state)
        open("")
        assertEquals(RestoreState.NeedsPassphrase("a.yidhan", Reason.PassphraseRequired.text), state)
        open("not the passphrase")
        assertEquals(RestoreState.NeedsPassphrase("a.yidhan", Reason.WrongPassphrase.text), state)
        assertNull(restorer.confirm())
        val start = file.decodeToString().indexOf("\"ciphertext\": \"") + 20
        pick(file.copyOf().also { it[start] = if (it[start] == 'A'.code.toByte()) 'B'.code.toByte() else 'A'.code.toByte() })
        open()
        assertEquals(RestoreState.NeedsPassphrase("a.yidhan", Reason.WrongPassphrase.text), state)
        assertNothingWritten()
    }

    @Test
    fun `a backup the web's importer refuses, or one with no notes, writes nothing at all`() {
        unlock()
        pick(sealed(payload(note("A"), note("x".repeat(201)))))
        open()
        assertEquals(RestoreState.Failed("Nothing was restored. Import failed: Title must be less than 200 characters"), state)
        pick(sealed(payload(note("A"), tags = """{"name":"One"},{"name":"one"}""")))
        open()
        assertEquals(RestoreState.Failed("Nothing was restored. Import failed: A tag with this name already exists"), state)
        pick(sealed(payload()))
        open()
        assertEquals(RestoreState.Failed(BackupCopy.EMPTY), state)
        assertNothingWritten()
    }

    @Test
    fun `nothing is restored into a library with a plaintext row, which stays closed`() {
        app.server.put(app.rows.note(1, "Here"))
        app.server.notes[app.rows.plaintext(2).id] = app.rows.plaintext(2)
        app.unlock()
        assertEquals(LibraryState.Failed(LibraryFailure.UNSAFE_DATA), app.library.state.value)
        pick(sealed(payload(note("A"))))
        assertEquals(RestoreState.Failed(BackupCopy.NOT_LOADED), state)

        // One that comes in the middle ends the restore too.
        val row = app.server.notes.remove(app.rows.plaintext(2).id)!!
        app.wait { app.library.load().join() }
        pick(sealed(payload(note("A"))))
        open()
        assertIs<RestoreState.Review>(state)
        app.server.notes[row.id] = row
        app.wait { app.library.load().join() }
        assertEquals(RestoreState.Failed(BackupCopy.NOT_LOADED), state)
        assertNull(restorer.confirm())
        assertEquals(emptyList(), app.server.writes)
        assertEquals(0, app.waiting)
    }

    @Test
    fun `a database that is behind takes no restore, and says why`() {
        // No answer at first, so the notes show and only the next sync finds it out.
        app.schema = SchemaVersionRead.Refused(null, null)
        unlock()
        app.schema = SchemaVersionRead.Version(0)
        app.wait { app.library.load().join() }
        pick(sealed(payload(note("A"))))
        open()
        confirm()
        assertEquals(RestoreState.Failed(LibraryCopy.EDITING_OFF), state)
        assertNothingWritten()
    }

    @Test
    fun `a lock or a sign-out at any step writes nothing, and the reader is told after`() {
        val file = sealed(payload(note("A"), tags = """{"name":"New"}"""))
        val waysOut = mapOf<String, () -> Unit>("lock" to { app.session.lock() }, "sign-out" to { app.wait { app.session.signOut().join() } })
        val steps = mapOf<String, () -> Unit>(
            "reading" to { holdingWork = CountDownLatch(1); restorer.asking(); restorer.picked(place(file)) },
            "passphrase" to { pick(file) },
            "opening" to { pick(file); holding = CountDownLatch(1); restorer.open(PASSPHRASE.toCharArray()) },
            "review" to { pick(file); open() },
            "restoring" to { pick(file); open(); holdingWork = CountDownLatch(1); restorer.confirm() },
        )
        for ((way, leave) in waysOut) for ((step, reach) in steps) {
            val name = "$way at $step"
            app = EditingApp()
            restorer = restorerOf(app)
            unlock()
            reach()
            leave()
            assertEquals(RestoreState.Failed(BackupCopy.LOCKED), state, name)
            holding?.countDown()
            holding = null
            holdingWork?.countDown()
            holdingWork = null
            app.pass()
            assertEquals(RestoreState.Failed(BackupCopy.LOCKED), state, name)
            assertNull(restorer.open(PASSPHRASE.toCharArray()), name)
            assertNull(restorer.confirm(), name)
            if (way == "lock") app.unlockAgain() else app.unlock()
            assertEquals(listOf<String?>("Here"), app.titles, name)
            assertNothingWritten(name)
            // It starts again from the file.
            assertEquals(1, restore(file).notes, name)
            app.scope.cancel()
        }
    }

    /** The write runs off this thread, so a lock can come before its end. */
    @Test
    fun `a lock or a cancel while the notes are being written takes all of it back`() {
        for ((name, leave) in mapOf<String, () -> Unit>("lock" to { app.session.lock() }, "cancel" to { restorer.cancel() })) {
            app = EditingApp()
            var isWriting = false
            val written = CountDownLatch(1)
            val left = CountDownLatch(1)
            restorer = restorerOf(app) {
                if (isWriting) {
                    written.countDown()
                    left.await()
                }
                Instant.now()
            }
            unlock()
            pick(sealed(payload(note("A"), note("B"), tags = """{"name":"New"}""")))
            open()
            isWriting = true
            val job = restorer.confirm()!!
            app.until { written.count == 0L }
            assertIs<RestoreState.Restoring>(state, name)
            leave()
            left.countDown()
            app.wait { job.join() }
            assertEquals(if (name == "lock") RestoreState.Failed(BackupCopy.LOCKED) else RestoreState.Idle, state, name)
            if (name == "lock") app.unlockAgain()
            assertEquals(listOf<String?>("Here"), app.titles, name)
            assertNothingWritten(name)
            app.scope.cancel()
        }
    }

    @Test
    fun `a cancel or a lock right after the last note was written does not hide what was restored`() {
        for ((name, leave) in mapOf<String, () -> Unit>("cancel" to { restorer.cancel() }, "lock" to { app.session.lock() })) {
            app = EditingApp()
            var isWriting = false
            val written = CountDownLatch(1)
            val left = CountDownLatch(1)
            restorer = restorerOf(app) {
                if (isWriting) {
                    written.countDown()
                    left.await()
                }
                Instant.now()
            }
            unlock()
            app.goOnline(false)
            // Another name each time: a note that is here already is not restored.
            pick(sealed(payload(note(name))))
            open()
            isWriting = true
            restorer.confirm()
            app.until { written.count == 0L }
            left.countDown()
            // The main thread has not heard of it yet.
            val isStored = (1..50).any {
                Thread.sleep(100)
                app.waiting > 0
            }
            assertTrue(isStored, "$name: $state")
            leave()
            app.pass()
            assertEquals(1, assertIs<RestoreState.Done>(state, name).result.notes, name)
            if (name == "lock") {
                assertTrue(app.sends.isScheduled)
                app.unlockAgain()
            }
            assertTrue(name in app.titles, name)
            app.scope.cancel()
        }
    }

    @Test
    fun `a file picked before a lock, or for another account, is not restored`() {
        unlock()
        val file = sealed(payload(note("A")))
        restorer.asking()
        app.session.lock()
        assertNull(restorer.picked(place(file)))
        assertEquals(RestoreState.Failed(BackupCopy.LOCKED), state)
        assertEquals(RestoreState.Idle, restorer.shownTo(noteId(9), state))
        app.unlockAgain()
        // The app was started again while the file screen was open: it is locked, and says so.
        val fresh = restorerOf(app)
        app.session.lock()
        fresh.picked(place(file))
        assertEquals(RestoreState.Failed(BackupCopy.LOCKED), fresh.state.value)
        app.unlockAgain()
        assertNothingWritten()
    }

    @Test
    fun `Cancel at any step drops the file and writes nothing`() {
        unlock()
        val file = sealed(payload(note("A")))
        pick(file)
        restorer.cancel()
        assertNull(restorer.open(PASSPHRASE.toCharArray()))
        pick(file)
        holding = CountDownLatch(1)
        restorer.open(PASSPHRASE.toCharArray())
        restorer.cancel()
        holding!!.countDown()
        app.pass()
        assertEquals(RestoreState.Idle, state)
        pick(file)
        open()
        restorer.cancel()
        assertNull(restorer.confirm())
        assertNothingWritten()
    }

    @Test
    fun `no passphrase, key or readable note is left in a file or a log, and the typed one is emptied`() {
        ShadowLog.reset()
        unlock()
        val file = sealed(payload(note("Secretive"), tags = """{"name":"New"}"""))
        for (typed in listOf("a wrong passphrase", PASSPHRASE)) {
            pick(file)
            val passphrase = typed.toCharArray()
            restorer.open(passphrase)!!.let {
                assertTrue(passphrase.all { char -> char == '\u0000' })
                app.wait { it.join() }
            }
        }
        confirm()
        app.pass()
        val key = unhex(app.account.masterKeyHex).copyOf(32)
        val secrets = listOf(PASSPHRASE, "a wrong passphrase", "Secretive").map { it.toByteArray() } + key
        val files = listOfNotNull(app.context.dataDir, app.context.externalCacheDir, app.context.getExternalFilesDir(null)).flatMap { it.walkTopDown() }.filter(File::isFile)
        assertTrue(files.any { it.name.startsWith("notes-") })
        for (found in files) for (secret in secrets) assertFalse(found.readBytes().holds(secret), found.path)
        for (line in ShadowLog.getLogs()) for (secret in secrets) assertFalse("${line.msg} ${line.throwable}".toByteArray().holds(secret), line.msg)
        assertFalse("Secretive" in state.toString())
    }

    private fun ByteArray.holds(part: ByteArray) = String(this, Charsets.ISO_8859_1).contains(String(part, Charsets.ISO_8859_1))

    // What it does

    @Test
    fun `a web backup restores every note and tag, and all of it is sent with its own dates`() {
        engine = testEngine
        unlock()
        app.server.putTag(noteId(50), "WORK")
        app.wait { app.library.load().join() }
        val fixture = Fixtures.read(File("../../tests/contract-fixtures/web-backup-restore.json"))
        // The web gave a note with no date the time it read the file.
        restorer = restorerOf(app) { Instant.parse(fixture.text("now")) }
        val backup = fixture.obj("backup")
        val expected = backup.list("notes")
        pick(backup.text("fileText").toByteArray())
        open(backup.text("passphrase"))
        val summary = assertIs<RestoreState.Review>(state).summary
        assertEquals(expected.size to backup.list("tags").size, summary.notes to summary.tags)
        assertEquals(backup.list("tags").size - 1, summary.newTags)
        assertNothingSent()
        confirm()
        assertEquals(RestoreResult(expected.size, 0, summary.newTags), assertIs<RestoreState.Done>(state).result)
        app.until { app.waiting == 0L && app.shown.notes.size == expected.size + 1 }
        val sent = app.server.notes.values.associateBy { (NoteCipher.read(it.fields, it.id, app.account.userId, app.account.master()) as ReadNote.Opened).text.title to Instant.parse(it.createdAt) }
        for (note in expected) {
            val row = checkNotNull(sent[note.text("title") to Instant.parse(note.text("createdAt"))])
            assertEquals(Instant.parse(note.text("updatedAt")), Instant.parse(row.displayUpdatedAt))
        }
        assertEquals(expected.flatMap { it.getValue("tags") as JsonArray }.size, app.server.links.size)
        // The tag that was there is the one the notes got.
        assertEquals(backup.list("tags").size, app.server.tags.size)
    }

    private fun assertNothingSent() = assertEquals(emptyList(), app.server.writes)

    @Test
    fun `a backup made here adds nothing here, and the same file twice adds nothing the second time`() {
        unlock()
        val exports = ExportController(app.library, app.scope, null, { BackupWriter(quick) })
        app.wait { exports.backUp(PASSPHRASE.toCharArray())!!.join() }
        val own = assertIs<ExportState.Ready>(exports.state.value)
        assertEquals(ExportFormat.ENCRYPTED_BACKUP, own.format)
        assertEquals(RestoreResult(0, 1, 0), restore(ByteArrayOutputStream().also(own.export.files.single()::writeTo).toByteArray()))
        assertNothingWritten()

        val file = sealed(payload(note("A"), note("B")))
        assertEquals(RestoreResult(2, 0, 0), restore(file))
        app.until { app.waiting == 0L }
        // Sent and pulled again, the notes are still the file's.
        app.wait { app.library.load().join() }
        val before = here()
        assertEquals(RestoreResult(0, 2, 0), restore(file))
        app.pass()
        assertEquals(before, here())
        assertEquals(3, app.server.notes.size)
    }

    @Test
    fun `offline, the notes show at once and are sent later`() {
        unlock()
        app.server.isDown = true
        app.goOnline(false)
        assertEquals(1, restore(sealed(payload(note("A")))).notes)
        app.until { app.titles.size == 2 }
        assertEquals(1, app.waiting)
        app.server.isDown = false
        app.goOnline(true)
        app.wait { app.library.load().join() }
        app.until { app.waiting == 0L }
        assertEquals(2, app.server.notes.size)
    }

    private companion object {
        const val PASSPHRASE = "fake Backup words 12"
    }
}
