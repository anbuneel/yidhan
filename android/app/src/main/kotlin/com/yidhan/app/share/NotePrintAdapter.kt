package com.yidhan.app.share

import android.content.Context
import android.os.Bundle
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.share.NoteShareCopy
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Lays a note out for the paper the reader picks in the system's print screen, and writes the
 * PDF to the file that screen gives. The app itself writes no file.
 */
internal class NotePrintAdapter(private val context: Context, private val title: String, private val document: NoteDocument) : PrintDocumentAdapter() {
    /** The system calls every function here on the main thread. */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var pages: NotePages? = null

    override fun onLayout(old: PrintAttributes?, new: PrintAttributes, cancel: CancellationSignal, callback: LayoutResultCallback, extras: Bundle?) {
        val size = new.mediaSize ?: PrintAttributes.MediaSize.ISO_A4
        // In thousandths of an inch, already turned for landscape.
        val paper = Paper((size.widthMils * 0.072f).roundToInt(), (size.heightMils * 0.072f).roundToInt())
        run(cancel, callback::onLayoutCancelled, { callback.onLayoutFailed(NoteShareCopy.PDF_FAILED) }) {
            val before = pages
            val laid = if (before?.paper == paper) before else withContext(Dispatchers.Default) { NotePages.of(context, title, document, paper) }
            pages = laid
            val info = PrintDocumentInfo.Builder(NoteShareCopy.fileName(title, "pdf"))
                .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT).setPageCount(laid.count).build()
            callback.onLayoutFinished(info, laid !== before)
        }
    }

    override fun onWrite(ranges: Array<out PageRange>, destination: ParcelFileDescriptor, cancel: CancellationSignal, callback: WriteResultCallback) {
        run(cancel, callback::onWriteCancelled, { callback.onWriteFailed(NoteShareCopy.PDF_FAILED) }) {
            val laid = checkNotNull(pages)
            withContext(Dispatchers.IO) {
                // The system closes the descriptor.
                ParcelFileDescriptor.AutoCloseOutputStream(destination.dup()).use { laid.writePdf(it) }
            }
            // The whole note: the system takes the pages it asked for out of it.
            callback.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
        }
    }

    override fun onFinish() {
        scope.cancel()
        pages = null
    }

    private fun run(cancel: CancellationSignal, cancelled: () -> Unit, failed: () -> Unit, body: suspend () -> Unit) {
        val job: Job = scope.launch {
            try {
                body()
            } catch (_: CancellationException) {
                cancelled()
            } catch (_: Exception) {
                failed()
            }
        }
        cancel.setOnCancelListener(job::cancel)
    }

    companion object {
        /** Opens the system's print screen. [context] is the activity: Android refuses any other. */
        fun print(context: Context, title: String, document: NoteDocument) {
            context.getSystemService(PrintManager::class.java)
                ?.print(NoteShareCopy.PRINT_JOB, NotePrintAdapter(context.applicationContext, title, document), null)
        }
    }
}
