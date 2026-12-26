package com.yidhan.app.editor

import android.text.Editable
import android.text.Selection
import android.text.Spanned
import android.view.inputmethod.BaseInputConnection
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorBuffer
import com.yidhan.core.editor.EditorText
import com.yidhan.core.editor.MarkBits
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.ListKind

/**
 * The text view's text, as the rules see it: marks are [MarkSpan]s and blocks are [BlockSpan]s.
 * No other span is ever read.
 */
internal class SpanBuffer(private val host: Host, private val style: EditorStyle) : EditorBuffer {
    /** What the text belongs to. */
    interface Host {
        val editable: Editable
        /** Runs a change the editor makes itself, so the host does not take it for typing. */
        fun changing(change: () -> Unit)
        fun show(content: Editable)
    }

    override val text: Editable get() = host.editable
    override val isComposing: Boolean get() = BaseInputConnection.getComposingSpanStart(text) >= 0

    override fun marks(from: Int, to: Int): IntArray = text.marks(from, to)
    override fun setMarks(from: Int, marks: IntArray) = text.setMarks(from, marks)

    override fun block(start: Int): EditorBlock =
        text.getSpans(start, start, BlockSpan::class.java).lastOrNull { text.getSpanStart(it) == start }?.block ?: EditorBlock.Paragraph

    override fun setBlock(start: Int, end: Int, block: EditorBlock) = text.setBlock(start, end, block)

    override fun replace(from: Int, to: Int, with: String) = host.changing {
        val anchor = Selection.getSelectionStart(text)
        val caret = Selection.getSelectionEnd(text)
        text.replace(from, to, with)
        // Text put in at the caret pushes it along. The caller moves it if it should move.
        if (anchor in 0..from && caret in 0..from) Selection.setSelection(text, anchor, caret)
    }

    /** Built apart from the view and handed over whole: the view then lays it out once. */
    override fun show(content: EditorText) {
        val new = QuietEditable(content.text)
        new.setMarks(0, content.marks)
        var start = 0
        for (block in content.blocks) {
            var end = start
            while (end < new.length && !new.endsParagraph(end)) end++
            end = minOf(end + 1, new.length)
            new.setBlock(start, end, block)
            start = end
        }
        new.placeItems()
        host.show(new)
    }

    /** Paragraphs came, went or became something else since [placeItems] ran. */
    private var itemsMoved = false

    /** Tells each item its number and whether it ends its list, after an edit. Draws again only those that changed. */
    fun placeItems() {
        if (itemsMoved) text.placeItems()
    }

    private fun Editable.placeItems() {
        itemsMoved = false
        val spans = getSpans(0, length, BlockSpan::class.java).sortedBy(::getSpanStart)
        var renumbered = length..0
        var first = 0
        while (first < spans.size) {
            val item = spans[first].block as? EditorBlock.Item
            var end = first + 1
            if (item != null) while (end < spans.size && spans[end].block == item) end++
            if (item != null) for (i in first until end) {
                val isOrdered = item.kind == ListKind.ORDERED
                val place = BlockSpan.Place(
                    number = if (isOrdered) i - first + 1 else 0,
                    digits = if (isOrdered) "${end - first}".length else 0,
                    endsList = i == end - 1,
                )
                val span = spans[i]
                val old = span.place
                if (old == place) continue
                span.place = place
                if (old.copy(number = place.number) == place) {
                    // Only another number of the same width. Laying out every later item for it is slow in a long list.
                    renumbered = minOf(renumbered.first, getSpanStart(span))..maxOf(renumbered.last, getSpanEnd(span))
                } else {
                    // Set again where it is: Android then lays the paragraph out and draws it again.
                    setSpan(span, getSpanStart(span), getSpanEnd(span), getSpanFlags(span))
                }
            }
            first = end
        }
        if (renumbered.first < renumbered.last) {
            setSpan(Redraw, renumbered.first, renumbered.last, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            removeSpan(Redraw)
        }
    }

    private fun Spanned.marks(from: Int, to: Int): IntArray {
        val out = IntArray(to - from)
        for (span in getSpans(from, to, MarkSpan::class.java)) {
            for (i in maxOf(from, getSpanStart(span)) until minOf(to, getSpanEnd(span))) out[i - from] = out[i - from] or span.bit
        }
        return out
    }

    private fun Editable.setMarks(from: Int, marks: IntArray) {
        val to = from + marks.size
        val now = marks(from, to)
        for (bit in BITS) {
            if (marks.indices.all { marks[it] and bit == now[it] and bit }) continue
            // Spans that touch the range join it, so one bold run stays one span.
            val touching = getSpans(maxOf(0, from - 1), minOf(length, to + 1), MarkSpan::class.java)
                .filter { it.bit == bit && getSpanEnd(it) >= from && getSpanStart(it) <= to }
            val left = touching.minOfOrNull(::getSpanStart)?.coerceAtMost(from) ?: from
            val right = touching.maxOfOrNull(::getSpanEnd)?.coerceAtLeast(to) ?: to
            touching.forEach(::removeSpan)
            var runStart = -1
            for (i in left..right) {
                val on = i < right && (i < from || i >= to || marks[i - from] and bit != 0)
                if (on && runStart < 0) runStart = i
                if (!on && runStart >= 0) {
                    // Neither end grows by itself: the rules decide what new text takes.
                    setSpan(MarkSpan(bit, style), runStart, i, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                    runStart = -1
                }
            }
        }
    }

    /** Puts exactly one block span on the paragraph, and clears what Android left inside it. */
    private fun Editable.setBlock(start: Int, end: Int, block: EditorBlock) {
        // A span at [end] belongs to the next paragraph, when there is one.
        val last = if (end > start && endsParagraph(end - 1)) end - 1 else end
        val spans = getSpans(start, end, BlockSpan::class.java).filter { getSpanStart(it) in start..last }
        val keep = spans.firstOrNull { it.block == block }
        spans.forEach { if (it !== keep) removeSpan(it) }
        if (keep == null || spans.size > 1) itemsMoved = true
        val isEmpty = start == end
        if (keep != null && getSpanStart(keep) == start && getSpanEnd(keep) == end && keep.isEmpty == isEmpty) return
        // Fixed at both ends, and allowed to be empty: an EXCLUSIVE_EXCLUSIVE span is not.
        val span = keep ?: BlockSpan(block, style)
        span.isEmpty = isEmpty
        setSpan(span, start, end, Spanned.SPAN_INCLUSIVE_EXCLUSIVE)
    }

    private companion object {
        val BITS = EditableMark.entries.map { MarkBits.of(it) } + MarkBits.BREAK
    }
}
