package com.yidhan.app.editor

import android.app.Activity
import android.content.Context
import android.os.Looper
import android.view.View
import android.widget.EditText
import android.widget.ScrollView
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.MarkBits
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

/** A checklist's item, as the web stores it. */
internal fun task(text: String, checked: Boolean = false, lists: String = "") =
    "<li data-checked=\"$checked\" data-type=\"taskItem\"><label><input type=\"checkbox\"${if (checked) " checked=\"\"" else ""} disabled=\"\"><span></span></label><div><p>$text</p>$lists</div></li>"

internal fun done(text: String, lists: String = "") = task(text, true, lists)
internal fun tl(vararg items: String) = "<ul data-type=\"taskList\">${items.joinToString("")}</ul>"

/** A link, as the web stores it. */
internal fun a(text: String, href: String = "https://a.example") = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"$href\">$text</a>"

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

/** Every paragraph has one block span, exactly over it, no mark span is empty, every tab has its span, and every paragraph knows its place. */
internal fun assertSpansAreClean(view: NoteEditText) {
    val text = view.text
    val ends = text.indices.filter(text::endsParagraph).map { it + 1 }
    val paragraphs = (listOf(0) + ends).zip(ends + text.length)
    val spans = text.getSpans(0, text.length, BlockSpan::class.java).sortedBy(text::getSpanStart)
    assertEquals(paragraphs, spans.map { text.getSpanStart(it) to text.getSpanEnd(it) })
    val marks = text.getSpans(0, text.length, MarkSpan::class.java)
    marks.forEach { assertTrue(text.getSpanEnd(it) > text.getSpanStart(it)) }
    // No two of a kind overlap, so a letter is in one link. A delete can leave two that touch.
    for (same in marks.groupBy { if (it.bit and MarkBits.LINK != 0) MarkBits.LINK else it.bit }.values) {
        same.sortedBy(text::getSpanStart).zipWithNext().forEach { (a, b) ->
            assertTrue(text.getSpanEnd(a) <= text.getSpanStart(b))
        }
    }
    assertEquals(text.indices.filter { text[it] == '\t' }, text.getSpans(0, text.length, TabSpan::class.java).map(text::getSpanStart).sorted())
    val paths = spans.map { (it.block as? EditorBlock.Item)?.path }
    spans.forEachIndexed { i, span ->
        val next = spans.getOrNull(i + 1)?.block
        fun shared(other: EditorBlock?) = other?.quotes.orEmpty().zip(span.block.quotes).takeWhile { (a, b) -> a == b }.size
        val alone = BlockSpan.Place(
            indent = view.style.indentAround(span.block),
            gap = next?.let { view.style.gapBetween(span.block, it) }?.takeIf { it != view.style.blockGap },
            quotesAbove = shared(spans.getOrNull(i - 1)?.block), quotesBelow = shared(next),
        )
        val path = paths[i] ?: return@forEachIndexed assertEquals(alone, span.place, "paragraph $i")
        val lists = path.indices.map { path.take(it + 1) }
        val indent = lists.sumOf { list -> view.style.indent(list, paths.count { it == list }) }
        // The items it is nested in: of each list around it, the last one before it.
        val around = lists.dropLast(1).map { list -> spans[paths.take(i).lastIndexOf(list)].block as EditorBlock.Item }
        val gap = paths.getOrNull(i + 1)?.takeIf { it.first() == path.first() }?.let { view.style.gapBetween(path, it) } ?: alone.gap
        val number = if (path.last().kind == ListKind.ORDERED) paths.take(i + 1).count { it == path } else 0
        assertEquals(alone.copy(number = number, indent = alone.indent + indent, gap = gap, tickedAround = around.count { it.checked }), span.place, "item $i")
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
