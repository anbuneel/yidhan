package com.yidhan.app.settings

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.session.fakeAccountDetails
import com.yidhan.app.session.signInAndUnlock
import com.yidhan.app.session.testSession
import com.yidhan.core.backup.BackupWriter
import com.yidhan.core.export.ExportController
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.vault.webAccount
import java.io.File
import java.io.FileNotFoundException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Before
import org.junit.Rule
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The place the reader picks: a folder outside the app, behind a documents provider. */
class FakeDocuments : ContentProvider() {
    override fun onCreate() = true
    private fun file(uri: Uri) = File(folder, checkNotNull(uri.lastPathSegment))

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (refusesWrites && 'w' in mode) throw FileNotFoundException()
        if (breaksWrites && 'w' in mode) {
            // Cut short, then the first write fails: this end only reads.
            file(uri).writeText("half")
            return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.MODE_READ_ONLY)
        }
        return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.parseMode(mode))
    }

    /** `DocumentsContract.deleteDocument`. */
    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        assertEquals("android:deleteDocument", method)
        @Suppress("DEPRECATION")
        file(checkNotNull(extras?.getParcelable("uri"))).delete()
        return Bundle()
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, args: Array<out String>?, order: String?) = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?) = 0
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = 0

    companion object {
        const val AUTHORITY = "com.example.documents"
        lateinit var folder: File
        var refusesWrites = false
        var breaksWrites = false
    }
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class ExportSaverTest {
    @get:Rule
    val picked = TemporaryFolder()

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private val account = webAccount("migrated")
    private val session = testSession(account, scope) { 0.seconds }
    private val library = Library(session, { LibraryRows(account).two() }, scope, Dispatchers.Unconfined)
    private val exports = ExportController(library, scope, { fakeAccountDetails }, { BackupWriter { _, _, _, length -> ByteArray(length) } }, Dispatchers.Unconfined)
    private val saver = ExportSaver(context.contentResolver, exports, scope, Dispatchers.Unconfined)

    @Before
    fun start() {
        FakeDocuments.folder = picked.root
        FakeDocuments.refusesWrites = false
        FakeDocuments.breaksWrites = false
        Robolectric.buildContentProvider(FakeDocuments::class.java).create(FakeDocuments.AUTHORITY)
    }

    private val ready get() = assertIs<ExportState.Ready>(exports.state.value)

    private fun prepare(format: ExportFormat = ExportFormat.JSON) = runBlocking {
        if (session.keyHolder.keys == null) session.signInAndUnlock(account)
        library.load().join()
        assertIs<LibraryState.Loaded>(library.state.value)
        exports.prepare(format)?.join()
        ready.export.files.single()
    }

    /** The system's file screen makes the document, empty, before it answers. */
    private fun place(text: String = ""): Uri {
        File(picked.root, "export.json").writeText(text)
        return Uri.parse("content://${FakeDocuments.AUTHORITY}/document/export.json")
    }

    private val written get() = File(picked.root, "export.json")

    private fun pick(uri: Uri?) = runBlocking { saver.picked(uri)?.join() }

    /** Every file the app itself has: files, cache, code cache, databases, preferences. */
    private fun appFiles() = listOfNotNull(context.dataDir, context.externalCacheDir, context.getExternalFilesDir(null))
        .flatMap { it.walkTopDown() }.filter(File::isFile)

    private fun assertNoCopy() {
        for (file in appFiles()) {
            val text = file.readBytes().decodeToString()
            for (words in listOf("fake note", "a@example.test", "fake-letter-token")) assertFalse(words in text, file.path)
        }
    }

    // Where it should not fire

    @Test
    fun `going back from the file screen writes nothing and keeps the export`() {
        saver.asking(prepare())
        pick(null)
        assertEquals(ExportState.Ready(ExportFormat.JSON, ready.export), exports.state.value)
        // A second answer has nothing to save either.
        pick(place())
        assertFalse(written.exists())
        assertNoCopy()
    }

    @Test
    fun `a lock while the reader picks a place writes nothing and takes the empty file back`() {
        saver.asking(prepare())
        session.lock()
        assertEquals(ExportState.Idle, exports.state.value)
        pick(place())
        assertFalse(written.exists())
        assertNoCopy()
    }

    @Test
    fun `a lock while the reader picks an older file to replace leaves that file whole`() {
        saver.asking(prepare())
        session.lock()
        pick(place("last month's backup"))
        assertEquals("last month's backup", written.readText())
    }

    @Test
    fun `a place that cannot be written keeps an older file, and half a file is taken away`() {
        val file = prepare()
        FakeDocuments.refusesWrites = true
        saver.asking(file)
        pick(place("last month's backup"))
        assertEquals("last month's backup", written.readText())
        assertTrue(ready.saveFailed)

        FakeDocuments.refusesWrites = false
        FakeDocuments.breaksWrites = true
        saver.asking(file)
        pick(place())
        assertFalse(written.exists())
        assertTrue(ready.saveFailed)
        assertEquals(emptySet(), ready.saved)

        saver.asking(file)
        saver.notAsked()
        assertTrue(ready.saveFailed)
    }

    // What it does

    @Test
    fun `every kind of export is written whole there, over a longer file too, and nowhere in the app`() {
        for (format in ExportFormat.PLAIN) {
            val file = prepare(format)
            saver.asking(file)
            pick(place("x".repeat(100_000)))
            assertEquals(file.size.toLong(), written.length())
            assertTrue("First fake note" in written.readText())
            assertEquals(format == ExportFormat.FULL_BACKUP, "fake-letter-token" in written.readText())
            assertEquals(setOf(file), ready.saved)
            assertNoCopy()
        }
        session.lock()
        assertEquals(ExportState.Idle, exports.state.value)
        assertNoCopy()
    }

    @Test
    fun `an encrypted backup is written whole there, and holds no word of a note`() {
        prepare()
        runBlocking { exports.backUp("fake Backup words 12".toCharArray())?.join() }
        val file = ready.export.files.single()
        assertEquals("application/octet-stream", file.mimeType)
        saver.asking(file)
        pick(place())
        assertEquals(file.size.toLong(), written.length())
        assertFalse("fake note" in written.readText())
        assertEquals(setOf(file), ready.saved)
        assertNoCopy()
    }
}
