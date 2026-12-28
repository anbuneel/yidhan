package com.yidhan.app.editor

import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ScrollView
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.yidhan.app.renderer.LocalReadingScale
import com.yidhan.app.theme.Theme
import com.yidhan.core.editor.EditableNote
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.NoteWriteStore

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

/** The title and the editor of [note], saved together, for as long as the caller is on screen. */
@Composable
fun rememberOpenNote(note: NoteForEditing, store: NoteWriteStore, keys: () -> HeldKeys?): OpenNote {
    val context = LocalContext.current
    val colors = editorColors
    val scope = rememberCoroutineScope()
    val scale = LocalReadingScale.current
    // Only a note read again makes a new one: this [note] is what was stored then, and saves have gone over it since.
    // It looks at its own version while it is made. The caller is not to be drawn again for each letter.
    val open = remember(note) { Snapshot.withoutReadObservation { OpenNote(context, note, colors, store, keys, scope, scale) } }
    LaunchedEffect(open, colors) { open.setColors(colors) }
    return open
}

/**
 * Shows [editor], with [title] above it in the same scroll, as the reader shows them. The caller
 * paints the page colour and keeps clear of the keyboard.
 */
@Composable
fun NoteEditor(editor: NoteEditText, modifier: Modifier = Modifier, title: NoteTitleEditText? = null) {
    val density = LocalDensity.current
    val (side, top) = with(density) { 20.dp.roundToPx() to 24.dp.roundToPx() }
    val titleTop = with(density) { 8.dp.roundToPx() }
    AndroidView(
        // The editor is as tall as its text and the ScrollView moves it. An EditText that
        // scrolls itself has no fling.
        factory = { context -> ScrollView(context).apply { isFillViewport = true } },
        update = { scroll ->
            val page = scroll.getChildAt(0) as LinearLayout? ?: LinearLayout(scroll.context).also {
                it.orientation = LinearLayout.VERTICAL
                scroll.addView(it, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            }
            val views = listOfNotNull(title, editor)
            if (views != (0 until page.childCount).map(page::getChildAt)) {
                page.removeAllViews()
                for (view in views) {
                    (view.parent as? ViewGroup)?.removeView(view)
                    // The editor takes what is left of the screen, so a tap below the text lands in it.
                    page.addView(view, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT, if (view === editor) 1f else 0f))
                }
            }
            title?.setPadding(side, titleTop, side, 0)
            editor.setPadding(side, if (title == null) top else with(density) { 20.dp.roundToPx() }, side, top)
        },
        // Compose lets a view draw outside its place, over the toolbar for one.
        modifier = modifier.clipToBounds(),
    )
}

private val editorColors: EditorColors
    @Composable @ReadOnlyComposable
    get() = Theme.colors.run {
        EditorColors(textNote.toArgb(), textPrimary.toArgb(), accent.toArgb(), accent.copy(alpha = 0.25f).toArgb(), textPlaceholder.toArgb(), textTertiary.toArgb(), onAccent.toArgb(), accentText.toArgb(), accentGlow.toArgb(), bgSecondary.toArgb(),
            quote = textSecondary.toArgb(), quoteBar = accent.copy(alpha = 0.4f).toArgb(), line = glassBorder.toArgb(),
        )
    }
