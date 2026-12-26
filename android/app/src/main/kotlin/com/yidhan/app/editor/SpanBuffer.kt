package com.yidhan.app.editor

import android.text.Editable
import android.text.Selection
import android.text.Spanned
import android.view.inputmethod.BaseInputConnection
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorBuffer
import com.yidhan.core.editor.EditorText
import com.yidhan.core.editor.LinkTable
import com.yidhan.core.editor.ListLevel
import com.yidhan.core.editor.MarkBits
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_LIST_DEPTH

/**
 * The text view's text, as the rules see it: marks and links are [MarkSpan]s and blocks are [BlockSpan]s.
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
    override val links = LinkTable()

    /** Goes up with each change here, so with each one that can move a mark. Typing always ends in [setMarks]. */
    var changes = 0
        private set
    override val isComposing: Boolean get() = BaseInputConnection.getComposingSpanStart(text) >= 0

    override fun marks(from: Int, to: Int): IntArray = text.marks(from, to)
    override fun setMarks(from: Int, marks: IntArray) {
        changes++
        text.setMarks(from, marks)
    }

    override fun block(start: Int): EditorBlock =
        text.getSpans(start, start, BlockSpan::class.java).lastOrNull { text.getSpanStart(it) == start }?.block ?: EditorBlock.Paragraph

    override fun setBlock(start: Int, end: Int, block: EditorBlock) {
        changes++
        text.setBlock(start, end, block)
    }

    override fun replace(from: Int, to: Int, with: String) = host.changing {
        changes++
        val anchor = Selection.getSelectionStart(text)
        val caret = Selection.getSelectionEnd(text)
        text.replace(from, to, with)
        // Text put in at the caret pushes it along. The caller moves it if it should move.
        if (anchor in 0..from && caret in 0..from) Selection.setSelection(text, anchor, caret)
    }

    /** Built apart from the view and handed over whole: the view then lays it out once. */
    override fun show(content: EditorText) {
        changes++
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

    /** Tells each item its number, its indent and what follows it, after an edit. Draws again only those that changed. */
    fun placeItems() {
        if (!itemsMoved) return
        changes++
        text.placeItems()
    }

    private fun Editable.placeItems() {
        itemsMoved = false
        val spans = getSpans(0, length, BlockSpan::class.java).sortedBy(::getSpanStart)
        val paths = spans.map { (it.block as? EditorBlock.Item)?.path }
        val counts = paths.groupingBy { it }.eachCount()
        val indents = mutableMapOf<List<ListLevel>, Int>()
        fun indent(path: List<ListLevel>): Int = if (path.isEmpty()) 0 else indents.getOrPut(path) {
            // A list with no items of its own cannot be: an item is nested in one.
            indent(path.dropLast(1)) + style.indent(path, counts.getValue(path))
        }
        val numbers = mutableMapOf<List<ListLevel>, Int>()
        // How many ticked items the last item of each depth is in, itself counted.
        val ticked = IntArray(MAX_LIST_DEPTH + 1)
        var renumbered = length..0
        spans.forEachIndexed { i, span ->
            val path = paths[i] ?: return@forEachIndexed
            val number = numbers.merge(path, 1, Int::plus)!!
            val next = paths.getOrNull(i + 1)
            val tickedAround = ticked[path.size - 1]
            ticked[path.size] = tickedAround + if ((span.block as EditorBlock.Item).checked) 1 else 0
            val place = BlockSpan.Place(
                number = if (path.last().kind == ListKind.ORDERED) number else 0,
                indent = indent(path),
                gap = if (next?.first() == path.first()) style.gapBetween(path, next) else null,
                tickedAround = tickedAround,
            )
            val old = span.place
            if (old == place) return@forEachIndexed
            span.place = place
            if (old.copy(number = place.number) == place) {
                // Only another number of the same width. Laying out every later item for it is slow in a long list.
                renumbered = minOf(renumbered.first, getSpanStart(span))..maxOf(renumbered.last, getSpanEnd(span))
            } else {
                // Set again where it is: Android then lays the paragraph out and draws it again.
                setSpan(span, getSpanStart(span), getSpanEnd(span), getSpanFlags(span))
            }
        }
        if (renumbered.first < renumbered.last) {
            setSpan(Redraw, renumbered.first, renumbered.last, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            removeSpan(Redraw)
        }
    }

    private fun Spanned.marks(from: Int, to: Int): IntArray {
        val out = IntArray(to - from)
        for (span in getSpans(from, to, MarkSpan::class.java)) {
            // A character is in one link. Text dropped into another link could bring its span along.
            val kept = if (span.bit and MarkBits.LINK != 0) MarkBits.LINK.inv() else -1
            for (i in maxOf(from, getSpanStart(span)) until minOf(to, getSpanEnd(span))) out[i - from] = out[i - from] and kept or span.bit
        }
        return out
    }

    private fun Editable.setMarks(from: Int, marks: IntArray) {
        val to = from + marks.size
        val now = marks(from, to)
        for (part in PARTS) {
            if (marks.indices.all { marks[it] and part == now[it] and part }) continue
            // Spans that touch the range join it, so one bold run, or one link, stays one span.
            val touching = getSpans(maxOf(0, from - 1), minOf(length, to + 1), MarkSpan::class.java)
                .filter { it.bit and part != 0 && getSpanEnd(it) >= from && getSpanStart(it) <= to }
            val left = touching.minOfOrNull(::getSpanStart)?.coerceAtMost(from) ?: from
            val right = touching.maxOfOrNull(::getSpanEnd)?.coerceAtLeast(to) ?: to
            val around = marks(left, right)
            touching.forEach(::removeSpan)
            var runStart = left
            var run = 0
            for (i in left..right) {
                val bit = if (i == right) 0 else (if (i in from until to) marks[i - from] else around[i - left]) and part
                if (bit == run) continue
                // Neither end grows by itself: the rules decide what new text takes.
                if (run != 0) setSpan(MarkSpan(run, style), runStart, i, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                run = bit
                runStart = i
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
        setSpan(span, start, end, Spanned.SPAN_INCLUSIVE_EXCLUSIVE or BlockSpan.PRIORITY)
    }

    private companion object {
        /** The parts of a mask a span holds one of. */
        val PARTS = EditableMark.entries.map { MarkBits.of(it) } + MarkBits.BREAK + MarkBits.LINK
    }
}
