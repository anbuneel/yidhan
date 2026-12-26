package com.yidhan.app.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.yidhan.app.R
import com.yidhan.app.session.SessionCard
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.theme.Theme
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.FadedNote
import com.yidhan.core.library.FadedNoteRetention
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.NoteActionCopy
import java.time.Instant

/**
 * The trash (`FadedNotesView.tsx`, `FadedNotesScreen` in `NoteActionViews.swift`): the notes deleted in
 * the last 30 days. Nothing here deletes one by itself.
 */
@Composable
internal fun FadedNotesScreen(
    faded: FadedNotes,
    now: Instant,
    onRestore: (LowercaseUuid) -> Unit,
    onDelete: (LowercaseUuid) -> Unit,
    onDeleteAll: (List<LowercaseUuid>) -> Unit,
    onRefresh: () -> Unit,
    onDone: () -> Unit,
    notice: @Composable () -> Unit = {},
) {
    // One that is put in the trash while the question is open is not among its notes.
    var asking by remember { mutableStateOf<Asking?>(null) }
    BackHandler(onBack = onDone)
    Column(Modifier.fillMaxSize().background(Theme.colors.bgPrimary).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))) {
        TopBar(
            NoteActionCopy.FADED,
            start = { IconButton(R.drawable.ic_back, LibraryCopy.BACK, onDone) },
            end = {
                val notes = (faded as? FadedNotes.Loaded)?.notes.orEmpty()
                if (notes.isNotEmpty()) TextButton(NoteActionCopy.DELETE_ALL, { asking = Asking(notes.map { it.note.id }, isAll = true) }, color = Theme.colors.destructive)
            },
        )
        Box(Modifier.weight(1f)) {
            PullToRefresh(onRefresh) {
                when {
                    faded == FadedNotes.Loading -> Message { Hint(LibraryCopy.LOADING) }
                    faded !is FadedNotes.Loaded -> Message { Hint(NoteActionCopy.FADED_FAILED) }
                    faded.notes.isEmpty() -> Message {
                        MessageTitle(NoteActionCopy.FADED_EMPTY_TITLE)
                        Hint(NoteActionCopy.FADED_EMPTY_BODY)
                    }
                    else -> LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        item("intro") {
                            BasicText(NoteActionCopy.FADED_INTRO, Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(vertical = 8.dp), style = sans(15, 22, Theme.colors.textSecondary))
                        }
                        items(faded.notes, key = { it.note.id.value }) { note ->
                            FadedRow(note, now, { onRestore(note.note.id) }, { asking = Asking(listOf(note.note.id), isAll = false) })
                        }
                    }
                }
            }
        }
        notice()
    }
    asking?.let { question ->
        val close = { asking = null }
        Dialog(close) {
            SessionCard(
                if (question.isAll) NoteActionCopy.DELETE_ALL_TITLE else NoteActionCopy.DELETE_FOREVER_TITLE,
                if (question.isAll) NoteActionCopy.deleteAllBody(question.notes.size) else NoteActionCopy.DELETE_FOREVER_BODY,
            ) {
                SessionPrimaryButton(
                    if (question.isAll) NoteActionCopy.DELETE_ALL else NoteActionCopy.DELETE_FOREVER,
                    {
                        close()
                        if (question.isAll) onDeleteAll(question.notes) else onDelete(question.notes.single())
                    },
                    Modifier.padding(bottom = 8.dp), isDestructive = true,
                )
                SessionQuietButton(NoteActionCopy.CANCEL, close)
            }
        }
    }
}

private class Asking(val notes: List<LowercaseUuid>, val isAll: Boolean)

@Composable
private fun FadedRow(faded: FadedNote, now: Instant, onRestore: () -> Unit, onDelete: () -> Unit) = Column(Modifier.widthIn(max = 640.dp).padding(top = 14.dp)) {
    val colors = Theme.colors
    val preview = faded.note.opened?.preview
    BasicText(preview?.title ?: LibraryCopy.LOCKED_TITLE, style = serif(18, 24, colors.textPrimary), maxLines = 2, overflow = TextOverflow.Ellipsis)
    val line = preview?.text.orEmpty().replace('\n', ' ')
    if (line.isNotEmpty()) BasicText(line, Modifier.padding(top = 4.dp), style = serif(15, 22, colors.textSecondary), maxLines = 1, overflow = TextOverflow.Ellipsis)
    BasicText(NoteActionCopy.countdown(FadedNoteRetention.daysRemaining(faded.deletedAt, now)), Modifier.padding(top = 4.dp), style = sans(13, 18, colors.textSecondary))
    // The words line up with the text above.
    FlowRow(Modifier.offset(x = (-12).dp)) {
        TextButton(NoteActionCopy.RESTORE, onRestore)
        TextButton(NoteActionCopy.DELETE_FOREVER, onDelete, color = colors.destructive)
    }
    Box(Modifier.fillMaxWidth().height(1.dp).background(colors.glassBorder))
}
