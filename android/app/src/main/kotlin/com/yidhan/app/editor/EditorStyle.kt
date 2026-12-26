package com.yidhan.app.editor

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.util.TypedValue
import androidx.annotation.ColorInt
import com.yidhan.app.R
import com.yidhan.app.renderer.ReadingFonts
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.notehtml.HeadingLevel
import kotlin.math.ceil
import kotlin.math.roundToInt

/** The colours of the editor, from the theme. */
internal data class EditorColors(
    @field:ColorInt val text: Int,
    @field:ColorInt val heading: Int,
    @field:ColorInt val accent: Int,
    @field:ColorInt val selection: Int,
    @field:ColorInt val placeholder: Int,
)

/**
 * How the editor draws a note: the reader's faces, sizes, line heights and gaps
 * (`NoteDocumentView.kt`), so a note looks the same read and edited. Sizes are in pixels and
 * follow the system font size and the text size in settings, as on the web.
 */
internal class EditorStyle(
    context: Context,
    var colors: EditorColors,
    /** The text size in settings (`LocalReadingScale`). */
    scale: Float = 1f,
) {
    /** One em of note text. */
    val em = context.px(ReadingFonts.BODY_SP) * scale

    /** What the view adds below every line. With it, a plain line is [BODY_LINE] em tall, an empty last one too. */
    val viewSpacing: Float

    private val sizes = HeadingLevel.entries.associateWith { context.px(HEADINGS.getValue(it).size) * scale }

    // Regular, bold, italic, bold italic: bit 1 is bold, bit 2 is italic.
    private val faces = listOf(
        R.font.piazzolla_regular, R.font.piazzolla_semi_bold, R.font.piazzolla_italic, R.font.piazzolla_semi_bold_italic,
    ).map(context.resources::getFont)

    val face: Typeface get() = faces[0]

    /** How far a line reaches above and below its baseline, without [viewSpacing]. */
    class Line(val ascent: Int, val descent: Int)

    private val lines: Map<HeadingLevel?, Line>

    init {
        val plain = Paint().apply { typeface = face; textSize = em }.fontMetricsInt
        viewSpacing = BODY_LINE * em - (plain.descent - plain.ascent)
        lines = mapOf<HeadingLevel?, Line>(null to Line(plain.ascent, plain.descent)) + HeadingLevel.entries.associateWith {
            val size = sizes.getValue(it)
            val letters = Paint().apply { typeface = faces[1]; textSize = size }.fontMetrics
            // A heading's line is shorter than its face, so the same is cut above and below.
            val change = size * HEADINGS.getValue(it).line - viewSpacing - (letters.descent - letters.ascent)
            Line((letters.ascent - change / 2).roundToInt(), (letters.descent + change / 2).roundToInt())
        }
    }

    /**
     * The same for every line of a block, whatever is in it, as on the web. Android's own
     * height would grow by two pixels where a bold word ends a paragraph: it measures the
     * `\n` after it in another font.
     */
    fun line(block: EditorBlock): Line = lines.getValue((block as? EditorBlock.Heading)?.level)

    // Lists: the reader's column, gap and disc (ListViews.kt), with its caps for large text sizes.

    private val density = context.resources.displayMetrics.density
    val markerGap = minOf(em * 5 / 19.2f, 8 * density).roundToInt()

    private val itemGap = (em * 4 / 19.2f).roundToInt()
    private val nestedGap = (em * 12 / 19.2f).roundToInt()

    /** The furthest an item's text goes, so that it keeps some width however deep it is. The view sets it from its own width. */
    var maxIndent = Int.MAX_VALUE

    fun fitIndents(width: Int) {
        maxIndent = (width - 96 * density).roundToInt().coerceAtLeast(0)
    }

    private val indent = minOf(em * 20 / 19.2f, 28 * density).roundToInt()

    /** Digits of one width, so "10." and "11." line up. */
    private val marker = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = face; textSize = em; fontFeatureSettings = "tnum" }
    private val numberWidths = mutableMapOf<Int, Int>()

    /** How far a list sets its items in: enough for a number of this many digits. None is a bullet. */
    fun itemIndent(digits: Int): Int = numberWidths.getOrPut(digits) {
        if (digits == 0) indent else maxOf(indent, ceil(marker.measureText("0".repeat(digits) + ".")).toInt() + markerGap)
    }

    /** Draws a number, or a disc for 0, that ends at [edge]. [dir] is -1 where the text runs from the right. */
    fun drawMarker(canvas: Canvas, number: Int, edge: Int, dir: Int, baseline: Int) {
        marker.color = colors.accent
        if (number == 0) {
            val radius = em * BULLET / 2
            canvas.drawCircle(edge - dir * radius, baseline - em * BULLET_CENTRE, radius, marker)
        } else {
            marker.textAlign = if (dir > 0) Paint.Align.RIGHT else Paint.Align.LEFT
            canvas.drawText("$number.", edge.toFloat(), baseline.toFloat(), marker)
        }
    }

    /** The same face with bold or italic added. A heading is bold already, so its bold text looks the same, as in the reader. */
    fun add(paint: Paint, bold: Boolean = false, italic: Boolean = false) {
        val now = faces.indexOf(paint.typeface).coerceAtLeast(0)
        paint.typeface = faces[now or (if (bold) 1 else 0) or (if (italic) 2 else 0)]
    }

    fun size(block: EditorBlock): Float = when (block) {
        EditorBlock.Paragraph, is EditorBlock.Item -> em
        is EditorBlock.Heading -> sizes.getValue(block.level)
    }

    fun gapBelow(gap: BlockSpan.Gap): Int = when (gap) {
        BlockSpan.Gap.ITEM -> itemGap
        BlockSpan.Gap.NESTED -> nestedGap
        BlockSpan.Gap.BLOCK -> em.roundToInt()
    }

    /** Space above a block, on top of the 1em after every block. The first block of a note has none. */
    fun gapAbove(block: EditorBlock): Float = when (block) {
        EditorBlock.Paragraph, is EditorBlock.Item -> 0f
        is EditorBlock.Heading -> (HEADINGS.getValue(block.level).gap - 1) * em
    }

    /** [size] in sp, [line] in em of it, [gap] above it in em of note text, from src/index.css. */
    private class HeadingStyle(val size: Float, val line: Float, val gap: Float)

    private companion object {
        const val BODY_LINE = 1.65f
        const val BULLET = 0.248f * 19 / 17
        const val BULLET_CENTRE = 0.218f * 19 / 17
        val HEADINGS = mapOf(
            HeadingLevel.ONE to HeadingStyle(32f, 1.21f, 32 / 19.2f),
            HeadingLevel.TWO to HeadingStyle(25f, 1.24f, 28 / 19.2f),
            HeadingLevel.THREE to HeadingStyle(19f, 1.33f, 24 / 19.2f),
        )

        fun Context.px(sp: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, resources.displayMetrics)
    }
}
