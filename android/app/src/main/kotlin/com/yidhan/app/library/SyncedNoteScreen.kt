package com.yidhan.app.library

import android.view.inputmethod.InputMethodManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import com.yidhan.app.R
import com.yidhan.app.conflict.ConflictForNote
import com.yidhan.app.editor.EditorToolbar
import com.yidhan.app.editor.FailedSaveBanner
import com.yidhan.app.editor.NoteEditor
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.editor.rememberOpenNote
import com.yidhan.app.session.SessionBody
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.session.SessionTitle
import com.yidhan.app.share.SharedWords
import com.yidhan.app.theme.Theme
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.store.AutosaveState

/**
 * The open [note] of an account that may edit: the editor, the two versions of a note in conflict, or
 * the reader with a line that says why it cannot be edited here. [onSettled] runs once the reader has
 * chosen a version.
 */
@Composable
internal fun SyncedNote(
    note: LibraryNote,
    notes: SyncedNotes,
    onClose: () -> Unit,
    onSettled: () -> Unit,
    share: @Composable (words: () -> SharedWords) -> Unit,
) = key(note.id) {
    val readings = notes.readings
    val view by produceState<NoteView?>(null, readings) { value = notes.read(note.id) }
    when (val shown = view) {
        // Being read. A gone note has nothing to show either.
        null -> Page(onClose) {}
        NoteView.Gone -> {
            Page(onClose) {}
            LaunchedEffect(Unit) { onClose() }
        }
        is NoteView.Editor -> key(shown) { EditorScreen(shown, notes, onClose, share) }
        is NoteView.ReadOnly -> ReaderScreen(note, onClose, share, LibraryCopy.editOnWeb(shown.reason))
        is NoteView.InConflict -> ConflictForNote(note.id, shown.conflicts, onSettled, onNotNow = onClose)
        NoteView.EditingOff -> ReaderScreen(note, onClose, share, LibraryCopy.EDITING_OFF)
        NoteView.Unreadable -> ReaderScreen(note, onClose, share, LibraryCopy.failureBody(LibraryFailure.DEVICE))
    }
}

@Composable
private fun Page(onBack: () -> Unit, end: @Composable () -> Unit = {}, content: @Composable () -> Unit) =
    Column(Modifier.fillMaxSize().background(Theme.colors.cardBg)) {
        TopBar(title = null, start = { IconButton(R.drawable.ic_back, LibraryCopy.BACK, onBack) }, end = end)
        content()
    }

@Composable
private fun EditorScreen(view: NoteView.Editor, notes: SyncedNotes, onClose: () -> Unit, share: @Composable (words: () -> SharedWords) -> Unit) {
    val open = rememberOpenNote(view.note, view.file, notes::held)
    DisposableEffect(open) {
        notes.showing(open, view)
        onDispose { notes.removed(open) }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { notes.flush() }
    if (view.note.isNew && view.kept == null) LaunchedEffect(open) { open.startWriting() }

    var isAsking by remember(open) { mutableStateOf(false) }
    fun leave() {
        notes.left(open)
        onClose()
    }
    // Saves first. Only words that no save could store keep the reader here.
    fun back() {
        if (open.saver.flush()) leave() else isAsking = true
    }
    BackHandler(onBack = ::back)
    Page(
        ::back,
        end = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                SaveStatus(open)
                share(open::words)
            }
        },
    ) {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
            FailedSaveBanner(open, Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
            if (open.isInTrash) NoteNotice(LibraryCopy.IN_TRASH)
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.TopCenter) {
                NoteEditor(open.editor, Modifier.widthIn(max = 720.dp).fillMaxSize(), open.title)
            }
            // safeDrawing has the keyboard in it, so the bar stands on it.
            EditorToolbar(open.editor, Modifier.background(Theme.colors.bgSecondary).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)))
        }
    }
    if (isAsking) LeaveQuestion(
        onCopy = { if (open.copy()) leave() else isAsking = false },
        onLeave = ::leave,
        onStay = { isAsking = false },
    )
}

private fun OpenNote.startWriting() {
    title.requestFocus()
    title.post { title.context.getSystemService(InputMethodManager::class.java)?.showSoftInput(title, 0) }
}

/** "Saved here" or "Synced", and nothing while an edit waits for its save. "Not saved" only once Copy has taken the banner away, which says it too. */
@Composable
private fun SaveStatus(open: OpenNote) {
    val state by open.saver.state.collectAsState()
    val isSaved by open.saver.isSaved.collectAsState()
    // A new note with no words yet is nowhere.
    if (open.saver.note.isNew && state == AutosaveState.Idle || open.failure(state) != null) return
    val status = NoteSaveCopy.status(state, isSaved, open.isConfirmed) ?: return
    BasicText(status, Modifier.padding(horizontal = 8.dp), style = sans(13, 18, if (status == NoteSaveCopy.NOT_SAVED) Theme.colors.error else Theme.colors.textSecondary), maxLines = 1)
}

/** A quiet line over the open note. */
@Composable
internal fun NoteNotice(text: String) = Hint(text, Modifier.fillMaxWidth().background(Theme.colors.bgSecondary).padding(horizontal = 20.dp, vertical = 10.dp))

/** Leaving while the words on screen are not saved. A tap beside it, and Back, stay. */
@Composable
internal fun LeaveQuestion(onCopy: () -> Unit, onLeave: () -> Unit, onStay: () -> Unit) = Dialog(onStay) {
    val shape = RoundedCornerShape(12.dp)
    Column(
        Modifier.widthIn(max = 400.dp).clip(shape).background(Theme.colors.bgPrimary).border(1.dp, Theme.colors.glassBorder, shape)
            .verticalScroll(rememberScrollState()).padding(24.dp),
    ) {
        SessionTitle(NoteSaveCopy.LEAVE_TITLE, Modifier.padding(bottom = 8.dp))
        SessionBody(NoteSaveCopy.LEAVE_BODY, Modifier.padding(bottom = 24.dp))
        SessionPrimaryButton(NoteSaveCopy.LEAVE_COPY, onCopy, Modifier.padding(bottom = 8.dp))
        SessionQuietButton(NoteSaveCopy.LEAVE_ANYWAY, onLeave)
        SessionQuietButton(NoteSaveCopy.STAY, onStay)
    }
}
