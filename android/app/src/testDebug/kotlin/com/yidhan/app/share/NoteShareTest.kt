package com.yidhan.app.share

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.os.Looper
import android.print.LayoutAnswer
import android.print.PrintAttributes
import android.print.WriteAnswer
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.gallery.rendererSamples
import com.yidhan.app.session.signInAndUnlock
import com.yidhan.app.session.testSession
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.notehtml.NoteHtmlParser
import com.yidhan.core.vault.webAccount
import java.io.File
import java.io.FileNotFoundException
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Before
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The PDF, the share sheet and the print screen. Every note is made up. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], shadows = [FakePdfDocument::class])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class NoteShareTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val a4 = Paper.of(Locale.UK)
    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private val account = webAccount("migrated")
    private val session = testSession(account, scope) { 0.seconds }
    private val library = Library(session, { LibraryRows(account).two() }, scope)
    private val sharer = NoteSharer(context, library)

    private fun document(html: String): NoteDocument = NoteHtmlParser.parse(html)
    private fun pages(html: String, title: String = "") = runBlocking { NotePages.of(context, title, document(html), a4) }

    private fun NotePages.bitmap(page: Int): Bitmap = Bitmap.createBitmap(paper.width * 2, paper.height * 2, Bitmap.Config.ARGB_8888).also {
        it.eraseColor(Color.WHITE)
        draw(page, Canvas(it).apply { scale(2f, 2f) })
    }

    /** The rows of the page with ink on them, in points, from the top. */
    private fun NotePages.ink(page: Int): List<Int> {
        val image = bitmap(page)
        val row = IntArray(image.width)
        return (0..<image.height).filter { y ->
            image.getPixels(row, 0, image.width, 0, y, image.width, 1)
            row.any { it != Color.WHITE }
        }.map { it / 2 }.distinct()
    }

    private fun appFiles() = listOfNotNull(context.dataDir, context.externalCacheDir, context.getExternalFilesDir(null))
        .flatMap { it.walkTopDown() }.filter(File::isFile).map { it.path }.toSet()

    private fun stream(share: Intent): Uri {
        val send = checkNotNull(IntentCompat.getParcelableExtra(share, Intent.EXTRA_INTENT, Intent::class.java))
        assertEquals(Intent.ACTION_SEND, send.action)
        assertTrue(send.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)
        val uri = checkNotNull(IntentCompat.getParcelableExtra(send, Intent.EXTRA_STREAM, Uri::class.java))
        assertEquals(uri, send.clipData?.getItemAt(0)?.uri)
        return uri
    }

    private fun read(uri: Uri) = context.contentResolver.openInputStream(uri)?.use {
        // Robolectric's pipe is a file: its reader does not wait for the writer.
        val end = System.nanoTime() + 5_000_000_000
        while (it.available() == 0 && System.nanoTime() < end) Thread.sleep(5)
        it.readBytes()
    }

    @Before
    fun unlock() = runBlocking { session.signInAndUnlock(account) }

    // The share sheet: where it should not fire

    @Test
    fun `a shared file is gone after a lock and after the next share, and is never written to the app's storage`() = runBlocking {
        val before = appFiles()
        val first = stream(checkNotNull(sharer.pdf("One", document("<p>one</p>"))))
        assertNotNull(read(first))
        val second = stream(checkNotNull(sharer.pdf("Two", document("<p>two</p>"))))
        assertNotEquals(first, second)
        assertFailsWith<FileNotFoundException> { read(first) }
        assertNull(context.contentResolver.query(first, null, null, null, null))
        assertEquals(before, appFiles())
        session.lock()
        assertFailsWith<FileNotFoundException> { read(second) }
        assertNull(context.contentResolver.getType(second))
    }

    @Test
    fun `a lock while the PDF is made shares nothing`() = runBlocking {
        val made = async(start = CoroutineStart.UNDISPATCHED) { sharer.pdf("Long", document("<p>words and words</p>".repeat(500))) }
        session.lock()
        assertNull(made.await())
    }

    @Test
    fun `no other app can open the provider without a grant, and nobody can write through it`(): Unit = runBlocking {
        val info = checkNotNull(context.packageManager.resolveContentProvider("${context.packageName}.shared", 0))
        assertFalse(info.exported)
        assertTrue(info.grantUriPermissions)
        val uri = stream(checkNotNull(sharer.pdf("One", document("<p>one</p>"))))
        assertFailsWith<FileNotFoundException> { context.contentResolver.openFileDescriptor(uri, "rw") }
        assertEquals(0, context.contentResolver.delete(uri, null, null))
        assertNotNull(read(uri))
    }

    @Test
    fun `the other app gets the PDF, its name and its size`() = runBlocking {
        val uri = stream(checkNotNull(sharer.pdf("My: note", document("<p>one</p>"))))
        val bytes = checkNotNull(read(uri))
        assertEquals("%PDF", bytes.decodeToString(0, 4))
        assertEquals("application/pdf", context.contentResolver.getType(uri))
        checkNotNull(context.contentResolver.query(uri, null, null, null, null)).use {
            assertTrue(it.moveToFirst())
            assertEquals("My note.pdf", it.getString(it.getColumnIndexOrThrow(OpenableColumns.DISPLAY_NAME)))
            assertEquals(bytes.size, it.getInt(it.getColumnIndexOrThrow(OpenableColumns.SIZE)))
        }
        assertFalse("My" in uri.toString())
    }

    // The print screen

    private fun waitFor(answers: List<String>): String {
        val end = System.nanoTime() + 20_000_000_000
        while (answers.isEmpty() && System.nanoTime() < end) {
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
        return answers.single()
    }

    private fun attributes(size: PrintAttributes.MediaSize) = PrintAttributes.Builder().setMediaSize(size).build()

    @Test
    fun `the note is laid out for the paper chosen and written only to the system's file`() {
        val before = appFiles()
        val adapter = NotePrintAdapter(context, "My: note", document("<p>words</p>".repeat(60)))
        fun layout(size: PrintAttributes.MediaSize) = LayoutAnswer().also { adapter.onLayout(null, attributes(size), CancellationSignal(), it, null) }
        val portrait = layout(PrintAttributes.MediaSize.ISO_A4)
        assertEquals("finished, changed true", waitFor(portrait.answers))
        assertEquals("My note.pdf", portrait.info?.name)
        assertEquals("finished, changed false", waitFor(layout(PrintAttributes.MediaSize.ISO_A4).answers))
        val landscape = layout(PrintAttributes.MediaSize.ISO_A4.asLandscape())
        assertEquals("finished, changed true", waitFor(landscape.answers))
        assertTrue(checkNotNull(landscape.info).pageCount > checkNotNull(portrait.info).pageCount)

        val system = File.createTempFile("spool", ".pdf")
        try {
            val answer = WriteAnswer()
            ParcelFileDescriptor.open(system, ParcelFileDescriptor.MODE_READ_WRITE).use {
                adapter.onWrite(arrayOf(), it, CancellationSignal(), answer)
                assertEquals("finished true", waitFor(answer.answers))
            }
            assertEquals("%PDF", system.readBytes().decodeToString(0, 4))
        } finally {
            system.delete()
        }
        adapter.onFinish()
        assertEquals(before, appFiles())
    }

    @Test
    fun `a cancelled layout and a print screen that closed finish nothing`() {
        val adapter = NotePrintAdapter(context, "", document("<p>words and words</p>".repeat(2_000)))
        val cancelled = LayoutAnswer()
        val signal = CancellationSignal()
        adapter.onLayout(null, attributes(PrintAttributes.MediaSize.ISO_A4), signal, cancelled, null)
        signal.cancel()
        assertEquals("cancelled", waitFor(cancelled.answers))
        val closed = LayoutAnswer()
        adapter.onLayout(null, attributes(PrintAttributes.MediaSize.ISO_A4), CancellationSignal(), closed, null)
        adapter.onFinish()
        assertEquals("failed", waitFor(closed.answers))
    }

    @Test
    fun `a lock while the print screen is open prints nothing more, laid out or not`() {
        val adapter = sharer.printAdapter("One", document("<p>words and words</p>".repeat(2_000)))
        val running = LayoutAnswer()
        adapter.onLayout(null, attributes(PrintAttributes.MediaSize.ISO_A4), CancellationSignal(), running, null)
        session.lock()
        assertEquals("failed", waitFor(running.answers))
        val later = LayoutAnswer()
        adapter.onLayout(null, attributes(PrintAttributes.MediaSize.ISO_A4), CancellationSignal(), later, null)
        assertEquals("failed", waitFor(later.answers))
    }

    // Pages

    @Test
    fun `nothing is drawn in the margins but the page number, however long a block is`() {
        val long = "word ".repeat(3_000)
        for (html in listOf("<p>$long</p>", "<pre>${"a line of code\n".repeat(200)}</pre>", "<blockquote><p>$long</p></blockquote>")) {
            val pages = pages(html, title = "A title")
            assertTrue(pages.count > 2)
            for (page in 0..<pages.count) {
                val ink = pages.ink(page)
                val text = ink.filter { it < a4.height - 46 }
                assertTrue(text.first() >= 45, "page $page starts at ${text.first()}")
                assertTrue(ink.any { it > a4.height - 35 }, "page $page has no number")
                // Every page but the last is filled.
                if (page < pages.count - 1) assertTrue(text.last() > a4.height - 90, "page $page ends at ${text.last()}")
            }
        }
        assertTrue(pages("<p>short</p>").ink(0).last() < 100, "one page has no number")
    }

    @Test
    fun `a heading is never the last thing on a page`() {
        var moved = 0
        for (lines in 20..60) {
            val filler = "<p>x</p>".repeat(lines)
            val alone = pages(filler)
            val headed = pages("$filler<h2>Heading</h2><p>Text under it</p>")
            // The heading and its text are on one page: a page of its own holds more than one line.
            val last = headed.ink(headed.count - 1).filter { it < a4.height - 46 }
            if (headed.count > alone.count) {
                moved++
                assertTrue(last.last() - last.first() > 25, "$lines paragraphs: the heading was left behind, $last of ${headed.count} and ${alone.count}")
            }
        }
        assertTrue(moved > 0)
    }

    @Test
    fun `an empty note is one page, and deep nesting still has room for text`() {
        assertEquals(1, pages("").count)
        val deep = "<blockquote><ul><li>".repeat(30) + "<p>deep words</p>" + "</li></ul></blockquote>".repeat(30)
        assertTrue(pages(deep).ink(0).isNotEmpty())
        assertEquals(1, pages(deep).count)
    }

    @Test
    @Config(sdk = [35])
    fun `draws every kind of block`() {
        val directory = File("build/outputs/print-gallery").apply { mkdirs() }
        val pages = pages(rendererSamples.joinToString("") { "<h2>${it.name}</h2>${it.html}" }, title = "Every block, இரண்டு שלום")
        assertTrue(pages.count > 1)
        for (page in 0..<pages.count) File(directory, "page-${page + 1}.png").outputStream().use { pages.bitmap(page).compress(Bitmap.CompressFormat.PNG, 100, it) }
        assertContentEquals(listOf(Paper(612, 792), Paper(595, 842)), listOf(Paper.of(Locale.US), Paper.of(Locale.GERMANY)))
    }
}
