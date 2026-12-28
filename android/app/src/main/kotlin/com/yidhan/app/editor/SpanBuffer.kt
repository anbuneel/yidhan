package com.yidhan.app.editor

import android.text.Editable
import android.text.Layout
import android.text.Selection
import android.text.Spanned
import android.text.TextDirectionHeuristics
import android.view.inputmethod.BaseInputConnection
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorBuffer
import com.yidhan.core.editor.EditorText
import com.yidhan.core.editor.LinkTable
import com.yidhan.core.editor.Place
import com.yidhan.core.editor.QuoteLevel
import com.yidhan.core.editor.MarkBits
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_LIST_DEPTH
import com.yidhan.core.notehtml.MAX_QUOTE_DEPTH
import com.yidhan.core.notehtml.NoteTextAlign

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

    /** Goes up when letters, a mark or a block have changed. Compose sees it. */
    var version by mutableIntStateOf(0)
        private set

    /** Somebody else has changed the letters, as a keyboard does. */
    fun lettersChanged() {
        version++
    }

    override val isComposing: Boolean get() = BaseInputConnection.getComposingSpanStart(text) >= 0

    override fun marks(from: Int, to: Int): IntArray = text.marks(from, to)
    override fun setMarks(from: Int, marks: IntArray) {
        changes++
        text.setMarks(from, marks)
        text.setTabs(from, from + marks.size)
    }

    override fun block(start: Int): EditorBlock =
        text.getSpans(start, start, BlockSpan::class.java).lastOrNull { text.getSpanStart(it) == start }?.block
            // Only a search of all the text misses none, whatever state Android's tree of spans is in.
            ?: text.getSpans(0, text.length, BlockSpan::class.java).lastOrNull { text.getSpanStart(it) == start }?.block
            ?: EditorBlock.Paragraph()

    override fun setBlock(start: Int, end: Int, block: EditorBlock) {
        changes++
        text.setBlock(start, end, block)
    }

    override fun replace(from: Int, to: Int, with: String) = host.changing {
        changes++
        version++
        val anchor = Selection.getSelectionStart(text)
        val caret = Selection.getSelectionEnd(text)
        text.replace(from, to, with)
        // Text put in at the caret pushes it along. The caller moves it if it should move.
        if (anchor in 0..from && caret in 0..from) Selection.setSelection(text, anchor, caret)
    }

    /** Built apart from the view and handed over whole: the view then lays it out once. */
    override fun show(content: EditorText) {
        changes++
        version++
        val new = QuietEditable(content.text)
        new.setMarks(0, content.marks)
        new.setTabs(0, new.length)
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

    /** The paragraphs something is drawn around, in order. */
    var framed = emptyList<BlockSpan>()
        private set

    /** Tells each paragraph its number, its indent and what is around it, after an edit. Draws again only those that changed. */
    fun placeItems() {
        if (!itemsMoved) return
        changes++
        text.placeItems()
    }

    private fun Editable.placeItems() {
        itemsMoved = false
        val spans = getSpans(0, length, BlockSpan::class.java).sortedBy(::getSpanStart)
        framed = spans.filter(BlockSpan::isFramed)
        val counts = spans.mapNotNull { it.block as? EditorBlock.Item }.groupingBy { it.places }.eachCount()
        val indents = mutableMapOf<List<Place>, Int>()
        fun indent(places: List<Place>): Int = if (places.isEmpty()) 0 else indents.getOrPut(places) {
            indent(places.dropLast(1)) + style.indent(places, counts[places] ?: 0)
        }
        val bars = mutableMapOf<List<Place>, List<Int>>()
        fun bars(places: List<Place>): List<Int> = if (places.none { it is QuoteLevel }) emptyList() else bars.getOrPut(places) {
            places.indices.filter { places[it] is QuoteLevel }.map { indent(places.take(it)) }
        }
        val numbers = mutableMapOf<List<Place>, Int>()
        // How many ticked items what is in the first places of a block is in, by how many places those are.
        val ticked = IntArray(MAX_LIST_DEPTH + MAX_QUOTE_DEPTH + 1)
        var renumbered = length..0
        spans.forEachIndexed { i, span ->
            val block = span.block
            val places = block.places
            val next = spans.getOrNull(i + 1)?.block
            for (depth in (if (i == 0) 0 else shared(spans[i - 1].block, block).size) until places.size) ticked[depth + 1] = ticked[depth]
            val around = ticked[places.size - if (block is EditorBlock.Item) 1 else 0]
            if (block is EditorBlock.Item) ticked[places.size] = around + if (block.checked) 1 else 0
            val place = BlockSpan.Place(
                number = if (block is EditorBlock.Item) numbers.merge(places, 1, Int::plus)!!.let { if (block.kind == ListKind.ORDERED) it else 0 } else 0,
                indent = indent(places) + style.boxIndent(block),
                gap = next?.let { style.gapBetween(block, it) }?.takeIf { it != style.blockGap },
                tickedAround = around,
                bars = bars(places),
                quotesAbove = if (i == 0) 0 else shared(spans[i - 1].block, block).count { it is QuoteLevel },
                quotesBelow = if (next == null) 0 else shared(block, next).count { it is QuoteLevel },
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

    private fun shared(a: EditorBlock, b: EditorBlock): List<Place> = a.places.zip(b.places).takeWhile { (one, other) -> one == other }.map { it.first }

    /** Gives each tab its [TabSpan], and takes one off a letter typed over a tab. */
    private fun Editable.setTabs(from: Int, to: Int) {
        for (span in getSpans(from, to, TabSpan::class.java)) {
            val start = getSpanStart(span)
            if (getSpanEnd(span) != start + 1 || this[start] != '\t') removeSpan(span)
        }
        for (i in from until to) {
            if (this[i] == '\t' && getSpans(i, i + 1, TabSpan::class.java).isEmpty()) setSpan(TabSpan(), i, i + 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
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
            version++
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
        if (keep == null || spans.size > 1) {
            itemsMoved = true
            version++
        }
        val isEmpty = start == end
        setAlign(start, end, block.align)
        if (keep != null && getSpanStart(keep) == start && getSpanEnd(keep) == end && keep.isEmpty == isEmpty) return
        // Fixed at both ends, and allowed to be empty: an EXCLUSIVE_EXCLUSIVE span is not.
        val span = keep ?: BlockSpan(block, style)
        span.isEmpty = isEmpty
        setSpan(span, start, end, Spanned.SPAN_INCLUSIVE_EXCLUSIVE or BlockSpan.PRIORITY)
    }

    /** The alignment is a span of its own, and not on an empty last paragraph: Android would align the one before with it. */
    private fun Editable.setAlign(start: Int, end: Int, align: NoteTextAlign?) {
        val now = getSpans(start, end, AlignSpan::class.java).filter { getSpanStart(it) in start until maxOf(end, start + 1) }
        val wanted = align?.takeIf { start < end && it != NoteTextAlign.JUSTIFY }?.let {
            // Left and right are the same for both writing directions, and Android asks for the side a line starts at.
            val isRtl = TextDirectionHeuristics.FIRSTSTRONG_LTR.isRtl(this, start, end - start)
            when (it) {
                NoteTextAlign.CENTER -> Layout.Alignment.ALIGN_CENTER
                NoteTextAlign.RIGHT -> if (isRtl) Layout.Alignment.ALIGN_NORMAL else Layout.Alignment.ALIGN_OPPOSITE
                else -> if (isRtl) Layout.Alignment.ALIGN_OPPOSITE else Layout.Alignment.ALIGN_NORMAL
            }
        }
        if (now.size == 1 && now[0].alignment == wanted && getSpanStart(now[0]) == start && getSpanEnd(now[0]) == end) return
        now.forEach(::removeSpan)
        if (wanted != null) setSpan(AlignSpan(wanted), start, end, Spanned.SPAN_INCLUSIVE_EXCLUSIVE)
    }

    private companion object {
        /** The parts of a mask a span holds one of. */
        val PARTS = EditableMark.entries.map { MarkBits.of(it) } + MarkBits.BREAK + MarkBits.LINK
    }
}
