package com.yidhan.app.editor

import android.graphics.Canvas
import android.graphics.Paint
import android.text.Layout
import android.text.Spanned
import android.text.TextPaint
import android.text.style.AlignmentSpan
import android.text.style.LeadingMarginSpan
import android.text.style.LineHeightSpan
import android.text.style.MetricAffectingSpan
import android.text.style.ReplacementSpan
import android.text.style.UpdateAppearance
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.MarkBits
import com.yidhan.core.notehtml.EditableMark
import kotlin.math.roundToInt

/**
 * One mark or one link, as [MarkBits] has it. Its own class, so a span the keyboard added (the
 * composing underline, a suggestion, pasted bold) is never read as something the writer chose. A
 * link is no `ClickableSpan`, so a tap on it only moves the caret.
 *
 * Android runs the paragraph's [BlockSpan] first ([BlockSpan.PRIORITY]). A mark adds to what that
 * set: a ticked item's line and faded colour stay under a link, and a heading's size under code.
 * The marks can come in any order.
 */
internal class MarkSpan(val bit: Int, private val style: EditorStyle) : MetricAffectingSpan() {
    private val mark = MarkBits.marks(bit).singleOrNull()

    /** What is painted behind the letters. [NoteEditText] does it: Android's own fills the gap below the line too. */
    val background: Int?
        get() = when (mark) {
            EditableMark.HIGHLIGHT -> style.colors.highlight
            EditableMark.CODE -> style.colors.code
            else -> null
        }

    override fun updateDrawState(paint: TextPaint) {
        updateMeasureState(paint)
        when {
            mark == EditableMark.UNDERLINE -> paint.isUnderlineText = true
            mark == EditableMark.STRIKE -> {
                paint.isStrikeThruText = true
                paint.alpha = (paint.alpha * STRUCK).roundToInt()
            }
            bit and MarkBits.LINK != 0 -> {
                paint.isUnderlineText = true
                val alpha = paint.alpha
                paint.color = style.colors.link
                paint.alpha = paint.alpha * alpha / 255
            }
        }
    }

    override fun updateMeasureState(paint: TextPaint) {
        if (mark == EditableMark.CODE) style.makeCode(paint)
        else style.add(paint, bold = mark == EditableMark.BOLD, italic = mark == EditableMark.ITALIC)
    }

    private companion object {
        /** The web's opacity for struck text. */
        const val STRUCK = 0.7f
    }
}

/** A tab, as wide as it takes to the next column of 8, as on the web and in the reader. Android's own is about one letter wide. */
internal class TabSpan : ReplacementSpan() {
    override fun getSize(paint: Paint, text: CharSequence, start: Int, end: Int, metrics: Paint.FontMetricsInt?): Int {
        var from = start
        while (from > 0 && text[from - 1] != '\n') from--
        var column = 0
        for (i in from until start) column += if (text[i] == '\t') COLUMNS - column % COLUMNS else 1
        return ((COLUMNS - column % COLUMNS) * paint.measureText("0")).roundToInt()
    }

    override fun draw(canvas: Canvas, text: CharSequence, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) = Unit

    private companion object {
        const val COLUMNS = 8
    }
}

/** The block a paragraph is. Exactly one covers each paragraph, its `\n` included. */
internal class BlockSpan(val block: EditorBlock, private val style: EditorStyle) : MetricAffectingSpan(), LineHeightSpan, LeadingMarginSpan {
    /** Where an item is in its list. [SpanBuffer.placeItems] sets it. */
    var place = Place()

    /**
     * It covers the empty last paragraph, so no character. Android then asks it about the
     * paragraph before, too.
     */
    var isEmpty = false

    /**
     * [number] is 0 in a list with no numbers. [indent] is how far the text is from the edge, all the
     * lists and quotes around it counted. [gap] is the space below, or null for the usual one.
     * [tickedAround] counts the ticked items this one is in, its own not counted. [bars] is where the bar
     * of each quote around it is, and [quotesAbove] and [quotesBelow] count the quotes it shares with the
     * paragraphs before and after it.
     */
    data class Place(
        val number: Int = 0, val indent: Int = 0, val gap: Int? = null, val tickedAround: Int = 0,
        val bars: List<Int> = emptyList(), val quotesAbove: Int = 0, val quotesBelow: Int = 0,
    )

    /** Something is drawn around it. */
    val isFramed: Boolean get() = !isEmpty && (block.isQuoted || block is EditorBlock.Code || block is EditorBlock.Rule)

    override fun getLeadingMargin(first: Boolean): Int = if (isEmpty) 0 else minOf(place.indent, style.maxIndent)

    /** The marker, beside the item's first line. Android calls a line after a hard break a first line too. */
    override fun drawLeadingMargin(
        canvas: Canvas, paint: Paint, x: Int, dir: Int, top: Int, baseline: Int, bottom: Int,
        text: CharSequence, start: Int, end: Int, first: Boolean, layout: Layout?,
    ) {
        if (block !is EditorBlock.Item || start != (text as Spanned).getSpanStart(this)) return
        style.drawMarker(canvas, block, place, x + dir * (getLeadingMargin(first) - style.markerGap(block.kind)), dir, baseline)
    }

    override fun updateDrawState(paint: TextPaint) {
        updateMeasureState(paint)
        style.color(block)?.let { paint.color = it }
        // The words of a ticked item, and all that is nested in it, as in the reader.
        if (ticked > 0) {
            paint.isStrikeThruText = true
            paint.color = style.faded(paint.color, ticked)
        }
    }

    /** How many ticked items its words are in. Each fades them once more. */
    val ticked: Int get() = place.tickedAround + if (block is EditorBlock.Item && block.checked) 1 else 0

    override fun updateMeasureState(paint: TextPaint) {
        style.setLetters(paint, block)
    }

    /**
     * The gap between blocks goes below a paragraph's last line, not above its first. Android
     * asks no span about an empty last line, so a gap above it would appear only with its
     * first letter.
     */
    override fun chooseHeight(text: CharSequence, start: Int, end: Int, spanStart: Int, lineTop: Int, metrics: Paint.FontMetricsInt) {
        if (isEmpty) return
        text as Spanned
        val line = style.line(block)
        metrics.ascent = line.ascent
        metrics.descent = line.descent
        val from = text.getSpanStart(this)
        if (start == from) {
            if (from > 0) metrics.ascent -= style.gapAbove(block).roundToInt()
            metrics.ascent -= style.boxPadding(block)
        }
        if (end == text.getSpanEnd(this)) {
            metrics.descent += style.boxPadding(block)
            if (text.endsParagraph(end - 1)) metrics.descent += place.gap ?: style.blockGap
        }
        metrics.top = metrics.ascent
        metrics.bottom = metrics.descent
    }

    companion object {
        /** In a span's flags: Android runs it before the spans with none. */
        const val PRIORITY = 1 shl Spanned.SPAN_PRIORITY_SHIFT
    }
}

/** The alignment of a paragraph that has one. */
internal class AlignSpan(private val alignment: Layout.Alignment) : AlignmentSpan {
    override fun getAlignment() = alignment
}

/** Put on some text and taken off again: the view then draws it anew and lays nothing out. */
internal object Redraw : UpdateAppearance

/** A `\n` that is not a hard break. */
internal fun Spanned.endsParagraph(i: Int): Boolean =
    this[i] == '\n' && getSpans(i, i + 1, MarkSpan::class.java).none {
        it.bit == MarkBits.BREAK && getSpanStart(it) <= i && getSpanEnd(it) > i
    }
