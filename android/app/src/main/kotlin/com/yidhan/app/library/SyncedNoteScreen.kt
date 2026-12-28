package com.yidhan.app.library

import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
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
import androidx.compose.runtime.mutableIntStateOf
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
import com.yidhan.app.editor.openKeyboard
import com.yidhan.app.editor.rememberOpenNote
import com.yidhan.app.letters.LetterDialog
import com.yidhan.app.session.SessionCard
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.share.SharedWords
import com.yidhan.app.theme.Theme
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.NoteActionCopy
import com.yidhan.core.sync.SyncLine

/**
 * The open [note] of an account that may edit: the editor, the two versions of a note in conflict, or
 * the reader with a line that says why it cannot be edited here. [tags] are all there are to choose
 * from. [onSettled] runs once the reader has chosen a version.
 */
@Composable
internal fun SyncedNote(
    note: LibraryNote,
    tags: List<LibraryTag>,
    notes: SyncedNotes,
    onClose: () -> Unit,
    onSettled: () -> Unit,
    share: @Composable (words: () -> SharedWords) -> Unit,
) = key(note.id) {
    val readings = notes.readings
    val opening = remember { readings }
    var isTagging by remember { mutableStateOf(false) }
    val activity = LocalActivity.current
    // Closed, and not only drawn again: the next opening starts afresh.
    DisposableEffect(Unit) { onDispose { if (activity?.isChangingConfigurations != true) notes.forgetPlace() } }
    var returns by remember { mutableIntStateOf(0) }
    val view by produceState<NoteView?>(null, readings, returns) {
        val read = notes.read(note.id, isOpening = readings == opening)
        // An editor on screen follows its note by itself. Another one in its place would take the caret away.
        if (read !is NoteView.Editor || !notes.isShowing(value)) value = read
    }
    // Back in front after another activity of the app showed the note: it is read again, with what was written there.
    LifecycleEventEffect(Lifecycle.Event.ON_START) { if (view is NoteView.Editor && !notes.isShowing(view)) returns++ }
    when (val shown = view) {
        // Being read. A gone note has nothing to show either.
        null -> Page(onClose) {}
        NoteView.Gone -> {
            Page(onClose) {}
            LaunchedEffect(Unit) { onClose() }
        }
        is NoteView.Editor -> key(shown) { EditorScreen(note, shown, notes, onClose, share, onTags = { isTagging = true }) }
        // Only its words are out of reach here.
        is NoteView.ReadOnly -> ReaderScreen(
            note, onClose, share, LibraryCopy.editOnWeb(shown.reason),
            menu = { NoteMenu(note, notes.actions, onTags = { isTagging = true }) },
            tags = {
                BlockedLine(notes)
                NoteLine(notes.actions)
                NoteTagLine(note.tags) { isTagging = true }
            },
        )
        is NoteView.InConflict -> ConflictForNote(note.id, shown.conflicts, onSettled, onNotNow = onClose)
        NoteView.EditingOff -> ReaderScreen(note, onClose, share, LibraryCopy.EDITING_OFF)
        NoteView.Unreadable -> ReaderScreen(note, onClose, share, LibraryCopy.failureBody(LibraryFailure.DEVICE))
    }
    val canTag = when (val shown = view) {
        is NoteView.Editor -> shown.file.basedOn != null
        is NoteView.ReadOnly -> true
        else -> false
    }
    // It goes for good when the note goes, or turns out to be in conflict.
    if (isTagging) if (canTag) TagPicker(note, tags, notes.actions) { isTagging = false } else LaunchedEffect(Unit) { isTagging = false }
}

@Composable
private fun Page(onBack: () -> Unit, end: @Composable () -> Unit = {}, content: @Composable () -> Unit) =
    Column(Modifier.fillMaxSize().background(Theme.colors.cardBg)) {
        TopBar(title = null, start = { IconButton(R.drawable.ic_back, LibraryCopy.BACK, onBack) }, end = end)
        content()
    }

@Composable
private fun EditorScreen(
    note: LibraryNote,
    view: NoteView.Editor,
    notes: SyncedNotes,
    onClose: () -> Unit,
    share: @Composable (words: () -> SharedWords) -> Unit,
    onTags: () -> Unit,
) {
    val open = rememberOpenNote(view.note, view.file, notes::held)
    val activity = LocalActivity.current
    // The phone was turned, or its theme changed: Android makes the activity again, and the reader is still here.
    fun isRemade() = activity?.isChangingConfigurations == true
    DisposableEffect(open) {
        notes.showing(open, view)
        onDispose { notes.removed(open, isRemade()) }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { notes.screenStopped(open, isRemade()) }
    LaunchedEffect(open) { if (!notes.returnTo(open) && view.note.isNew && view.kept == null) open.startWriting() }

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
    // A new note with no words yet is nowhere, and one in the trash has only a restore.
    val canChange = view.file.basedOn != null && !open.isInTrash
    Page(
        ::back,
        end = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                SaveStatus(notes, open)
                share(open::words)
                if (canChange) NoteMenu(note, notes.actions, onTags)
            }
        },
    ) {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
            FailedSaveBanner(open, Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
            BlockedLine(notes)
            NoteLine(notes.actions)
            if (open.isInTrash) Column(Modifier.fillMaxWidth().background(Theme.colors.bgSecondary), horizontalAlignment = Alignment.CenterHorizontally) {
                NoteNotice(LibraryCopy.IN_TRASH)
                TextButton(NoteActionCopy.RESTORE, { notes.actions.restore(note.id) })
            }
            // Its space is there before a new note's first save, or that would push the words down under the writer.
            if (!open.isInTrash) NoteTagLine(note.tags, canTag = canChange, onTags)
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.TopCenter) {
                NoteEditor(open.editor, Modifier.widthIn(max = 720.dp).fillMaxSize(), open.title)
            }
            // safeDrawing has the keyboard in it, so the bar stands on it.
            EditorToolbar(open.editor, Modifier.background(Theme.colors.bgSecondary).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)))
        }
    }
    notes.letter?.let { sheet -> LetterDialog(sheet, onClose = { notes.closeLetter(sheet) }) }
    if (isAsking) LeaveQuestion(
        onCopy = { if (open.copy()) leave() else isAsking = false },
        onLeave = ::leave,
        onStay = { isAsking = false },
    )
}

private fun OpenNote.startWriting() {
    title.requestFocus()
    title.openKeyboard()
}

/** "Saved here" or "Synced", and nothing while an edit waits for its save. "Not saved" only once Copy has taken the banner away, which says it too. */
@Composable
private fun SaveStatus(notes: SyncedNotes, open: OpenNote) {
    // Compose sees every other change that [SyncedNotes.status] reads.
    open.saver.state.collectAsState().value
    open.saver.savedVersion.collectAsState().value
    val status = notes.status(open) ?: return
    BasicText(status, Modifier.padding(horizontal = 8.dp), style = sans(13, 18, if (status == NoteSaveCopy.NOT_SAVED) Theme.colors.error else Theme.colors.textSecondary), maxLines = 1)
}

/** The line about blocked changes, this note's or another's. The rest of what the library says there is no news here. */
@Composable
private fun BlockedLine(notes: SyncedNotes) {
    if (notes.syncLine is SyncLine.Blocked) SyncLineView(notes.syncLine, notes::retryBlocked)
}

/** The line after an action on the open note. The one about a note that was deleted before waits in the library, with its Undo. */
@Composable
private fun NoteLine(actions: NoteActions) {
    if (actions.notice?.undo == null) ActionNotice(actions)
}

/** A quiet line over the open note. */
@Composable
internal fun NoteNotice(text: String) = Hint(text, Modifier.fillMaxWidth().background(Theme.colors.bgSecondary).padding(horizontal = 20.dp, vertical = 10.dp))

/** Leaving while the words on screen are not saved. A tap beside it, and Back, stay. */
@Composable
internal fun LeaveQuestion(onCopy: () -> Unit, onLeave: () -> Unit, onStay: () -> Unit) = Dialog(onStay) {
    SessionCard(NoteSaveCopy.LEAVE_TITLE, NoteSaveCopy.LEAVE_BODY) {
        SessionPrimaryButton(NoteSaveCopy.LEAVE_COPY, onCopy, Modifier.padding(bottom = 8.dp))
        SessionQuietButton(NoteSaveCopy.LEAVE_ANYWAY, onLeave)
        SessionQuietButton(NoteSaveCopy.STAY, onStay)
    }
}
