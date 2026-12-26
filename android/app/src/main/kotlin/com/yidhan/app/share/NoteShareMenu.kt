package com.yidhan.app.share

import android.content.Context
import android.content.Intent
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
import com.yidhan.core.library.Library
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.share.NoteShareCopy
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Makes a note's PDF for the share sheet. A lock or a sign-out drops it, made or not. On the main thread, like [Library]. */
class NoteSharer(private val context: Context, library: Library) {
    private var clears = 0

    init {
        library.onCleared {
            clears++
            SharedFiles.clear()
        }
    }

    /** The share sheet with the note as a PDF, or null when the notes were cleared while it was made. */
    suspend fun pdf(title: String, document: NoteDocument): Intent? {
        val started = clears
        val bytes = withContext(Dispatchers.Default) { NotePages.of(context, title, document, Paper.of(Locale.getDefault())).toPdf() }
        if (clears != started) return null
        return SharedFiles.shareIntent(context, NoteShareCopy.fileName(title, "pdf"), "application/pdf", bytes)
    }
}

/** A note's readable copies: a PDF for another app, and paper. The menu says they are not encrypted. */
@Composable
internal fun NoteShareMenu(title: String, document: NoteDocument, sharer: NoteSharer) {
    val context = LocalContext.current
    // Leaving the note stops the work.
    val scope = rememberCoroutineScope()
    var isWorking by remember { mutableStateOf(false) }
    fun sharePdf() {
        if (isWorking) return
        isWorking = true
        scope.launch {
            try {
                sharer.pdf(title, document)?.let(context::startActivity)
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
            MenuItem(NoteShareCopy.PRINT) { NotePrintAdapter.print(context, title, document) },
        ),
        heading = NoteShareCopy.COPIES_HEADING,
    )
}
