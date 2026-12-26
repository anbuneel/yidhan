package com.yidhan.app.gallery

import android.util.Log
import android.widget.FrameLayout
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.yidhan.app.editor.EditorSelfCheck
import com.yidhan.app.editor.FailedSaveBanner
import com.yidhan.app.editor.NoteEditor
import com.yidhan.app.editor.rememberNoteEditor
import com.yidhan.app.editor.rememberOpenNote
import com.yidhan.app.theme.Theme
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.NoteWrite
import com.yidhan.core.store.NoteWriteStore
import java.util.UUID
import kotlinx.coroutines.delay

private val SAMPLE = "<h1>A heading</h1><p>Plain, <strong>bold</strong>, <em>italic</em> and " +
    "<strong><em>both</em></strong>.<br>A line after a hard break.</p><h2>A smaller heading</h2><ul><li><p>A bullet item</p></li><li><p>Another, with enough words to run on to a second line of its own" +
    "</p></li></ul><p>More words.</p>" + "<ol>" + (1..11).joinToString("") { "<li><p>Item $it</p></li>" } + "</ol><p>The end.</p>"

/** The editor on a sample note, with plain buttons and the HTML of the last save. Nothing is stored. */
@Composable
internal fun EditorScreen() {
    val note = remember { (openNote(SAMPLE) as NoteOpening.Editable).note }
    val editor = rememberNoteEditor(note)
    var saved by remember { mutableStateOf("Not changed") }
    var on by remember { mutableStateOf("") }
    DisposableEffect(editor) {
        editor.onEdit = {
            when (val save = editor.takeSave()) {
                is EditorSave.Html -> saved = save.html
                EditorSave.Composing -> saved = "(composing)"
                EditorSave.Unchanged -> Unit
            }
        }
        editor.onStateChange = { on = editor.typingState.run { "$block $marks" } }
        onDispose { editor.onEdit = {}; editor.onStateChange = {} }
    }
    Column(Modifier.fillMaxSize()) {
        NoteEditor(editor, Modifier.fillMaxWidth().weight(1f))
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            Button("B") { editor.toggleMark(EditableMark.BOLD) }
            Button("I") { editor.toggleMark(EditableMark.ITALIC) }
            for (level in HeadingLevel.entries) Button("H${level.number}") { editor.toggleHeading(level) }
            Button("Text") { editor.setParagraph() }
            Button("• List") { editor.toggleList(ListKind.BULLET) }
            Button("1. List") { editor.toggleList(ListKind.ORDERED) }
            Button("Indent") { editor.indent() }
            Button("Outdent") { editor.outdent() }
            Button("Break") { editor.insertHardBreak() }
            Button("Undo") { editor.undo() }
            Button("Redo") { editor.redo() }
        }
        Label(on, Theme.colors.textSecondary)
        Column(Modifier.heightIn(max = 72.dp).verticalScroll(rememberScrollState())) { Label(saved, Theme.colors.textTertiary) }
    }
}

/** A new note with its title. It has no keys, so every save fails, a moment after an edit. Nothing is stored. */
@Composable
internal fun FailedSaveScreen() {
    val note = remember { NoteForEditing.new(LowercaseUuid(UUID.randomUUID())) }
    val store = remember {
        object : NoteWriteStore {
            override val userId = note.userId
            override fun apply(write: NoteWrite) = Unit
        }
    }
    val open = rememberOpenNote(note, store) { null }
    Column(Modifier.fillMaxSize()) {
        FailedSaveBanner(open, Modifier.padding(horizontal = 12.dp, vertical = 8.dp))
        NoteEditor(open.editor, Modifier.fillMaxWidth().weight(1f), open.title)
    }
}

/** Runs [EditorSelfCheck] in this window and shows its lines, which also go to Logcat. */
@Composable
internal fun EditorSelfCheckScreen() {
    val context = LocalContext.current
    val window = remember { FrameLayout(context) }
    val lines = remember { mutableStateListOf<String>() }
    LaunchedEffect(window) {
        while (window.height == 0) delay(50)
        EditorSelfCheck(
            window,
            // Long enough for a layout, a frame and the scroll's animation, on a slow emulator too.
            settle = { delay(700) },
            log = {
                Log.i("EditorSelfCheck", it)
                lines += it
            },
        ).run()
    }
    Column(Modifier.fillMaxSize()) {
        AndroidView({ window }, Modifier.fillMaxWidth().weight(1f))
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
            for (line in lines) Label(line, Theme.colors.textPrimary)
        }
    }
}

@Composable
private fun Label(text: String, color: Color) =
    BasicText(text, Modifier.padding(horizontal = 12.dp, vertical = 2.dp), style = TextStyle(color = color, fontSize = 14.sp))

@Composable
private fun Button(text: String, onClick: () -> Unit) = BasicText(
    text,
    Modifier.clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 14.dp),
    style = TextStyle(color = Theme.colors.accentText, fontSize = 16.sp),
)
