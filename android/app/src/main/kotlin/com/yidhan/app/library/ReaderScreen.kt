package com.yidhan.app.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.renderer.NoteDocumentView
import com.yidhan.app.renderer.scaledForReading
import com.yidhan.app.share.SharedWords
import com.yidhan.app.theme.Theme
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.notehtml.NoteHtmlParser
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * One note, read-only. A locked note never gets here (`Library.open`) and would show an empty page.
 * [notice] says why an account that may edit cannot edit this one, and [menu] and [tags] are what it can
 * still change.
 */
@Composable
internal fun ReaderScreen(note: LibraryNote, onClose: () -> Unit, share: @Composable (words: () -> SharedWords) -> Unit, notice: String? = null, menu: @Composable () -> Unit = {}, tags: @Composable () -> Unit = {}) {
    val text = note.opened?.text
    // Null until parsed, off the main thread: a note can be 500,000 characters.
    val document by produceState<NoteDocument?>(null, text) {
        value = text?.let { withContext(Dispatchers.Default) { NoteHtmlParser.parse(it.content) } }
    }
    Column(Modifier.fillMaxSize().background(Theme.colors.cardBg)) {
        TopBar(
            title = null,
            start = { IconButton(R.drawable.ic_back, LibraryCopy.BACK, onClose) },
            end = {
                Row {
                    document?.let { share { SharedWords(text?.title.orEmpty(), it) } }
                    menu()
                }
            },
        )
        if (notice != null) NoteNotice(notice)
        tags()
        Box(
            Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal)),
            contentAlignment = Alignment.TopCenter,
        ) {
            val bottom = WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom).asPaddingValues().calculateBottomPadding()
            document?.let {
                NoteDocumentView(
                    it,
                    Modifier.widthIn(max = 720.dp),
                    PaddingValues(start = 20.dp, top = 8.dp, end = 20.dp, bottom = bottom + 32.dp),
                    // An untitled note has no heading here: its first line is the top of the body.
                    header = text?.title?.takeIf(String::isNotEmpty)?.let { title ->
                        { BasicText(title, Modifier.semantics { heading() }, style = serif(32, 39, Theme.colors.textPrimary).scaledForReading()) }
                    },
                )
            }
        }
    }
}
