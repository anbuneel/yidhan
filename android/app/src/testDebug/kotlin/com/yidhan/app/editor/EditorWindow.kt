package com.yidhan.app.editor

import android.app.Activity
import android.content.Context
import android.os.Looper
import android.view.View
import android.widget.EditText
import android.widget.ScrollView
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.ListKind
import java.time.Duration
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf

internal fun activity(): Activity = Robolectric.buildActivity(Activity::class.java).setup().get()

/** Shows [make]'s view in a real window, in a ScrollView as `NoteEditor` does. */
internal fun <T : EditText> showEditor(height: Int = 600, make: (Context) -> T): T {
    val activity = activity()
    val view = make(activity)
    val scroll = ScrollView(activity).apply { addView(view) }
    activity.setContentView(scroll)
    view.requestFocus()
    view.layoutIn(height)
    return view
}

/** The editor on a note, with the caret at its start. */
internal fun editorWith(html: String, height: Int = 600): NoteEditText {
    val note = (openNote(html) as? NoteOpening.Editable ?: error("does not open: $html")).note
    // Focus puts the caret at the end.
    return showEditor(height) { EditorSelfCheck.newEditor(it, note) }.apply { setSelection(0) }
}

/** What a save would store now. Taking it makes it the saved version. */
internal fun NoteEditText.saved(): String = when (val save = takeSave()) {
    is EditorSave.Html -> save.html
    else -> save.toString()
}

/** Makes the ScrollView [height] tall and draws. A smaller height is what an open keyboard does. */
internal fun View.layoutIn(height: Int) {
    val scroll = parent as View
    scroll.layoutParams = scroll.layoutParams.apply { this.height = height }
    settleLooper()
    check(scroll.height == height) { "the window is too small: ${scroll.height}" }
}

internal fun settleLooper() = shadowOf(Looper.getMainLooper()).idle()

/**
 * Runs what a phone does on its next frames. Robolectric draws only when a layout is waiting,
 * and Android scrolls to the caret just before drawing, then animates the ScrollView.
 */
internal fun View.drawFrames() {
    settleLooper()
    viewTreeObserver.dispatchOnPreDraw()
    repeat(20) {
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(50))
        (parent as View).computeScroll()
    }
}

/** Every paragraph has one block span, exactly over it, no mark span is empty, and every item knows its place. */
internal fun assertSpansAreClean(view: NoteEditText) {
    val text = view.text
    val ends = text.indices.filter(text::endsParagraph).map { it + 1 }
    val paragraphs = (listOf(0) + ends).zip(ends + text.length)
    val spans = text.getSpans(0, text.length, BlockSpan::class.java).sortedBy(text::getSpanStart)
    assertEquals(paragraphs, spans.map { text.getSpanStart(it) to text.getSpanEnd(it) })
    text.getSpans(0, text.length, MarkSpan::class.java).forEach { assertTrue(text.getSpanEnd(it) > text.getSpanStart(it)) }
    val paths = spans.map { (it.block as? EditorBlock.Item)?.path }
    spans.forEachIndexed { i, span ->
        val path = paths[i] ?: return@forEachIndexed
        val indent = path.indices.sumOf { depth ->
            val items = paths.count { it == path.take(depth + 1) }
            view.style.itemIndent(if (path[depth].kind == ListKind.ORDERED) "$items".length else 0)
        }
        val gap = when (paths.getOrNull(i + 1)?.first()) {
            path.first() -> if (paths[i + 1] == path) BlockSpan.Gap.ITEM else BlockSpan.Gap.NESTED
            else -> BlockSpan.Gap.BLOCK
        }
        val number = if (path.last().kind == ListKind.ORDERED) paths.take(i + 1).count { it == path } else 0
        assertEquals(BlockSpan.Place(number, indent, gap), span.place, "item $i")
    }
}

/** The layout that followed every edit must equal one built from the final text. */
internal fun assertLayoutIsFresh(view: NoteEditText) {
    fun lines() = (0 until view.lineCount).map {
        view.layout.run { listOf(getLineStart(it), getLineTop(it), getLineBottom(it), getLineLeft(it).toInt(), getLineWidth(it).toInt()) }
    }
    settleLooper()
    val followed = lines()
    val layout = view.layout
    // Android drops its layout when this changes, and builds a new one.
    view.includeFontPadding = true
    view.includeFontPadding = false
    settleLooper()
    assertTrue(layout !== view.layout)
    lines().zip(followed).forEachIndexed { i, (want, got) -> assertEquals(want, got, "line $i") }
    assertEquals(view.lineCount, followed.size)
}
