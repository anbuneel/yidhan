package com.yidhan.app.spike

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.text.Layout
import android.text.Spanned
import android.text.TextPaint
import android.text.style.LeadingMarginSpan
import android.text.style.MetricAffectingSpan

// THROWAWAY: the K4-1 editor spike. Debug builds only. K4-2 and K4-3 replace all of it.

/** Per-character marks, as bits. [BREAK] sits on a newline that is a <br>, not a new block. */
internal object Mark {
    const val BOLD = 1
    const val ITALIC = 2
    const val BREAK = 4
    val ALL = intArrayOf(BOLD, ITALIC, BREAK)
}

internal enum class Block {
    PARAGRAPH, HEADING, BULLET, ORDERED;

    val isList get() = this == BULLET || this == ORDERED
}

/**
 * One mark. Its own class, so the serializer never mistakes a span the keyboard added (the
 * composing underline, a suggestion, pasted bold) for something the reader wrote.
 */
internal class MarkSpan(val bit: Int) : MetricAffectingSpan() {
    override fun updateDrawState(paint: TextPaint) = style(paint)
    override fun updateMeasureState(paint: TextPaint) = style(paint)

    private fun style(paint: TextPaint) {
        val add = when (bit) {
            Mark.BOLD -> Typeface.BOLD
            Mark.ITALIC -> Typeface.ITALIC
            else -> return
        }
        val now = paint.typeface?.style ?: Typeface.NORMAL
        paint.typeface = Typeface.create(paint.typeface, if (now == Typeface.NORMAL || now == add) add else Typeface.BOLD_ITALIC)
    }
}

/** The block a paragraph is. Exactly one covers each paragraph, terminator included. */
internal class BlockSpan(val block: Block, val density: Float) : MetricAffectingSpan(), LeadingMarginSpan {
    var ordinal = 0

    override fun updateDrawState(paint: TextPaint) = style(paint)
    override fun updateMeasureState(paint: TextPaint) = style(paint)

    private fun style(paint: TextPaint) {
        if (block == Block.HEADING) paint.textSize *= 1.4f
    }

    override fun getLeadingMargin(first: Boolean) = if (block.isList) (28 * density).toInt() else 0

    /** "•", "3." or nothing. */
    val marker: String
        get() = when (block) {
            Block.BULLET -> "•"
            Block.ORDERED -> "$ordinal."
            else -> ""
        }

    override fun drawLeadingMargin(
        canvas: Canvas, paint: Paint, x: Int, dir: Int, top: Int, baseline: Int, bottom: Int,
        text: CharSequence, start: Int, end: Int, first: Boolean, layout: Layout,
    ) {
        // Android starts a "first" line after every newline, so a <br> would draw the marker
        // again. Only the line the item starts on has one.
        if (!block.isList || (text as Spanned).getSpanStart(this) != start) return
        val gap = 8 * density
        val at = if (dir > 0) x + getLeadingMargin(true) - gap - paint.measureText(marker)
        else x - getLeadingMargin(true) + gap
        canvas.drawText(marker, at, baseline.toFloat(), paint)
    }
}
