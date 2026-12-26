package com.yidhan.app.share

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import androidx.core.content.IntentCompat
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.core.notehtml.NoteHtmlParser
import java.io.File
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

/** The phone's own PDF writer and pipe, which the JVM tests do not have. Every note is made up. */
class NotePdfTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext

    private fun pdf(html: String, title: String) = runBlocking { NotePages.of(context, title, NoteHtmlParser.parse(html), Paper.of(Locale.UK)) }

    /** How many dark pixels each page of the finished file has. */
    private fun ink(bytes: ByteArray): List<Int> {
        val file = File.createTempFile("note", ".pdf", context.cacheDir)
        try {
            file.writeBytes(bytes)
            PdfRenderer(ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)).use { pdf ->
                return List(pdf.pageCount) { index ->
                    pdf.openPage(index).use { page ->
                        assertEquals(595 to 842, page.width to page.height)
                        val image = Bitmap.createBitmap(page.width, page.height, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.WHITE) }
                        page.render(image, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        IntArray(image.width * image.height).also { image.getPixels(it, 0, image.width, 0, 0, image.width, image.height) }
                            .count { Color.red(it) < 128 }
                    }
                }
            }
        } finally {
            file.delete()
        }
    }

    @Test
    fun aNoteBecomesPagesAnotherAppCanRead() {
        val pages = pdf("<h1>Heading</h1><p>இரண்டு words</p><pre>code\n</pre>" + "<ul><li><p>An item</p></li></ul>".repeat(80), "A title")
        val bytes = runBlocking { pages.toPdf() }
        val ink = ink(bytes)
        assertEquals(pages.count, ink.size)
        assertTrue(ink.all { it > 100 }, "$ink")

        val share = SharedFiles.shareIntent(context, "note.pdf", "application/pdf", bytes)
        val send = checkNotNull(IntentCompat.getParcelableExtra(share, android.content.Intent.EXTRA_INTENT, android.content.Intent::class.java))
        val uri = checkNotNull(IntentCompat.getParcelableExtra(send, android.content.Intent.EXTRA_STREAM, Uri::class.java))
        assertContentEquals(bytes, context.contentResolver.openInputStream(uri)?.use { it.readBytes() })
        SharedFiles.clear()
    }

    /** The longest note the app takes: 500,000 characters. */
    @Test
    fun theLongestNoteFitsInMemory() {
        val start = SystemClock.elapsedRealtime()
        val pages = pdf("<p>${"words in a paragraph ".repeat(20)}</p>".repeat(1_170), "Long")
        val bytes = runBlocking { pages.toPdf() }
        Log.i("PDF-TIMING", "${pages.count} pages, ${bytes.size} bytes, ${SystemClock.elapsedRealtime() - start} ms")
        assertTrue(pages.count > 100)
    }
}
