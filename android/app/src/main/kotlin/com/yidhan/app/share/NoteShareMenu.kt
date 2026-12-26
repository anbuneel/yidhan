package com.yidhan.app.share

import android.content.Context
import android.content.Intent
import android.print.PrintDocumentAdapter
import android.print.PrintManager
import android.widget.Toast
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import com.yidhan.app.R
import com.yidhan.app.library.MenuButton
import com.yidhan.app.library.MenuItem
import com.yidhan.core.letters.LetterCopy
import com.yidhan.core.library.Library
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.share.NoteShareCopy
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Hands a note to the share sheet and the print screen. A lock or a sign-out drops it, made or not. On the main thread, like [Library]. */
class NoteSharer(private val context: Context, library: Library) {
    private var clears = 0
    private var printing: NotePrintAdapter? = null

    init {
        library.onCleared {
            clears++
            SharedFiles.clear()
            printing?.drop()
            printing = null
        }
    }

    /** The share sheet with the note as a PDF, or null when the notes were cleared while it was made. */
    suspend fun pdf(title: String, document: NoteDocument): Intent? {
        val started = clears
        val bytes = withContext(Dispatchers.Default) { NotePages.of(context, title, document, Paper.of(Locale.getDefault())).toPdf() }
        if (clears != started) return null
        return SharedFiles.shareIntent(context, NoteShareCopy.fileName(title, "pdf"), "application/pdf", bytes)
    }

    /** What the system's print screen asks for the note's pages. */
    fun printAdapter(title: String, document: NoteDocument): PrintDocumentAdapter =
        NotePrintAdapter(context, title, document).also { printing = it }
}

/** A note as it leaves the app: the words on screen when the reader asks. */
class SharedWords(val title: String, val document: NoteDocument) {
    /** Never prints the note. */
    override fun toString() = "SharedWords"
}

/**
 * The letter, then a note's readable copies: a PDF for another app, and paper. The menu says that the
 * copies are not encrypted. [onLetter] is null where no letter can be made.
 */
@Composable
internal fun NoteShareMenu(words: () -> SharedWords, sharer: NoteSharer, onLetter: (() -> Unit)? = null) {
    val context = LocalContext.current
    // Leaving the note stops the work.
    val scope = rememberCoroutineScope()
    var isWorking by remember { mutableStateOf(false) }
    fun sharePdf() {
        if (isWorking) return
        isWorking = true
        scope.launch {
            try {
                words().run { sharer.pdf(title, document) }?.let(context::startActivity)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                Toast.makeText(context, NoteShareCopy.PDF_FAILED, Toast.LENGTH_LONG).show()
            } finally {
                isWorking = false
            }
        }
    }
    MenuButton(
        R.drawable.ic_share,
        NoteShareCopy.MENU,
        listOf(
            MenuItem(NoteShareCopy.PDF, action = ::sharePdf),
            MenuItem(NoteShareCopy.PRINT) {
                context.getSystemService(PrintManager::class.java)?.print(NoteShareCopy.PRINT_JOB, words().run { sharer.printAdapter(title, document) }, null)
            },
        ),
        heading = NoteShareCopy.COPIES_HEADING,
        first = onLetter?.let { MenuItem(LetterCopy.MENU_ITEM, action = it) },
    )
}
