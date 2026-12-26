package com.yidhan.app.editor

import android.view.ViewGroup
import android.widget.ScrollView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yidhan.app.theme.Theme
import com.yidhan.core.editor.EditableNote

/**
 * The editor for [note], for as long as the caller is on screen. The caller sets its callbacks
 * and calls its commands.
 */
@Composable
fun rememberNoteEditor(note: EditableNote): NoteEditText {
    val context = LocalContext.current
    val colors = editorColors
    val editor = remember(context, note) { NoteEditText(context, note, colors) }
    LaunchedEffect(editor, colors) { editor.setColors(colors) }
    return editor
}

/** Shows [editor]. The caller paints the page colour and keeps clear of the keyboard. */
@Composable
fun NoteEditor(editor: NoteEditText, modifier: Modifier = Modifier) {
    val (side, top) = with(LocalDensity.current) { 20.dp.roundToPx() to 24.dp.roundToPx() }
    AndroidView(
        // The editor is as tall as its text and the ScrollView moves it. An EditText that
        // scrolls itself has no fling.
        factory = { context -> ScrollView(context).apply { isFillViewport = true } },
        update = { scroll ->
            if (editor.parent !== scroll) {
                (editor.parent as? ViewGroup)?.removeView(editor)
                scroll.removeAllViews()
                scroll.addView(editor)
            }
            editor.setPadding(side, top, side, top)
        },
        modifier = modifier,
    )
}

private val editorColors: EditorColors
    @Composable @ReadOnlyComposable
    get() = Theme.colors.run {
        EditorColors(textNote.toArgb(), textPrimary.toArgb(), accent.toArgb(), accent.copy(alpha = 0.25f).toArgb())
    }
