package com.yidhan.app.editor

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.util.TypedValue
import androidx.annotation.ColorInt
import com.yidhan.app.R
import com.yidhan.app.renderer.ReadingFonts
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.ListLevel
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import kotlin.math.ceil
import kotlin.math.pow
import kotlin.math.roundToInt

/** The colours of the editor, from the theme. */
internal data class EditorColors(
    @field:ColorInt val text: Int,
    @field:ColorInt val heading: Int,
    @field:ColorInt val accent: Int,
    @field:ColorInt val selection: Int,
    @field:ColorInt val placeholder: Int,
    /** An empty task box, and the check in a ticked one. */
    @field:ColorInt val box: Int,
    @field:ColorInt val onAccent: Int,
    @field:ColorInt val link: Int,
    /** Behind highlighted words, and behind inline code. */
    @field:ColorInt val highlight: Int,
    @field:ColorInt val code: Int,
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

    // Lists: the reader's column, gap, disc and box (ListViews.kt), with its caps for large text sizes.

    private val density = context.resources.displayMetrics.density
    private val markerGap = minOf(em * 5 / 19.2f, 8 * density).roundToInt()
    private val boxGap = minOf(em * 8 / 19.2f, 10 * density).roundToInt()

    /** The side of a task box. */
    val boxSize = em * 17.6f / 19.2f

    /** Between a marker and its text. */
    fun markerGap(kind: ListKind) = if (kind == ListKind.TASK) boxGap else markerGap

    /** The space below an item with the path [path], when the item right after it has the path [next]. */
    fun gapBetween(path: List<ListLevel>, next: List<ListLevel>): Int {
        val shared = path.zip(next).takeWhile { (a, b) -> a == b }.size
        // A list's own margin. It is smaller for a checklist inside another.
        fun margin(lists: List<ListLevel>) = lists.getOrNull(shared)?.let { if (it.isTask && lists.take(shared).any(ListLevel::isTask)) 4f else 12f } ?: 0f
        val item = if (next.size > shared) 0f else if (next.last().isTask) 5.6f else 4f
        return (em * maxOf(item, margin(path), margin(next)) / 19.2f).roundToInt()
    }

    /** The furthest an item's text goes, so that it keeps some width however deep it is. The view sets it from its own width. */
    var maxIndent = Int.MAX_VALUE

    fun fitIndents(width: Int) {
        maxIndent = (width - 96 * density).roundToInt().coerceAtLeast(0)
    }

    private val indent = minOf(em * 20 / 19.2f, 28 * density).roundToInt()

    /** Digits of one width, so "10." and "11." line up. */
    private val marker = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = face; textSize = em; fontFeatureSettings = "tnum" }
    private val numberWidths = mutableMapOf<Int, Int>()

    /** How far the last list of [path], with this many [items], sets them in from the list around it. */
    fun indent(path: List<ListLevel>, items: Int): Int = when (path.last().kind) {
        ListKind.BULLET -> itemIndent(0)
        ListKind.ORDERED -> itemIndent("$items".length)
        // A checklist inside another is set in once more, as in the reader.
        ListKind.TASK -> boxSize.roundToInt() + boxGap + if (path.dropLast(1).any(ListLevel::isTask)) indent else 0
    }

    /** Enough for a number of this many digits. None is a bullet. */
    private fun itemIndent(digits: Int): Int = numberWidths.getOrPut(digits) {
        if (digits == 0) indent else maxOf(indent, ceil(marker.measureText("0".repeat(digits) + ".")).toInt() + markerGap)
    }

    /** [color] at 60% for each ticked item it is in, as the web's nested opacity compounds. */
    @ColorInt
    fun faded(@ColorInt color: Int, tickedItems: Int): Int {
        if (tickedItems == 0) return color
        val alpha = ((color ushr 24) * 0.6f.pow(tickedItems)).roundToInt()
        return color and 0xFFFFFF or (alpha shl 24)
    }

    /**
     * Draws [item]'s disc, number or box, ending at [edge]. [dir] is -1 where the text runs from the
     * right. An item's own tick does not fade its box, one around it does.
     */
    fun drawMarker(canvas: Canvas, item: EditorBlock.Item, place: BlockSpan.Place, edge: Int, dir: Int, baseline: Int) {
        marker.color = faded(colors.accent, place.tickedAround)
        when (item.kind) {
            ListKind.BULLET -> {
                val radius = em * BULLET / 2
                canvas.drawCircle(edge - dir * radius, baseline - em * BULLET_CENTRE, radius, marker)
            }
            ListKind.ORDERED -> {
                marker.textAlign = if (dir > 0) Paint.Align.RIGHT else Paint.Align.LEFT
                canvas.drawText("${place.number}.", edge.toFloat(), baseline.toFloat(), marker)
            }
            ListKind.TASK -> drawBox(canvas, item.checked, place.tickedAround, if (dir > 0) edge - boxSize else edge.toFloat(), baseline - em * BOX_CENTRE - boxSize / 2)
        }
    }

    private val boxPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    /** The reader's `TaskCheckbox`: the web's box, in shares of its 17.6px. */
    private fun drawBox(canvas: Canvas, checked: Boolean, tickedAround: Int, left: Float, top: Float) {
        val px = boxSize / 17.6f
        fun box(inset: Float, radius: Float) = canvas.drawRoundRect(
            left + inset * px, top + inset * px, left + boxSize - inset * px, top + boxSize - inset * px, radius * px, radius * px, boxPaint,
        )
        if (!checked) {
            boxPaint.style = Paint.Style.STROKE
            boxPaint.strokeWidth = 2 * px
            boxPaint.color = faded(colors.box, tickedAround)
            return box(inset = 1f, radius = 3f)
        }
        boxPaint.style = Paint.Style.FILL
        boxPaint.color = faded(colors.accent, tickedAround)
        box(inset = 0f, radius = 4f)
        boxPaint.style = Paint.Style.STROKE
        boxPaint.strokeWidth = 2.5f * px
        boxPaint.color = faded(colors.onAccent, tickedAround)
        val check = Path().apply {
            moveTo(left + 4.4f * px, top + 9.2f * px)
            lineTo(left + 7.6f * px, top + 12.4f * px)
            lineTo(left + 13.4f * px, top + 5.4f * px)
        }
        canvas.drawPath(check, boxPaint)
    }

    /** The same face with bold or italic added. A heading is bold already, so its bold text looks the same, as in the reader. */
    fun add(paint: Paint, bold: Boolean = false, italic: Boolean = false) {
        val now = faces.indexOf(paint.typeface).coerceAtLeast(0)
        paint.typeface = faces[now or (if (bold) 1 else 0) or (if (italic) 2 else 0)]
    }

    private val codeFaces = listOf(R.font.courier_prime_regular, R.font.courier_prime_bold).map(context.resources::getFont)

    /** Inline code, as the reader shows it: a little smaller than the text around it, and bold in a heading. */
    fun makeCode(paint: Paint) {
        paint.typeface = codeFaces[faces.indexOf(paint.typeface).coerceAtLeast(0) and 1]
        paint.textSize *= CODE_SIZE
    }

    fun size(block: EditorBlock): Float = when (block) {
        EditorBlock.Paragraph, is EditorBlock.Item -> em
        is EditorBlock.Heading -> sizes.getValue(block.level)
    }

    /** The space below a block that is in no list with the next one. */
    val blockGap = em.roundToInt()

    /** Space above a block, on top of the 1em after every block. The first block of a note has none. */
    fun gapAbove(block: EditorBlock): Float = when (block) {
        EditorBlock.Paragraph, is EditorBlock.Item -> 0f
        is EditorBlock.Heading -> (HEADINGS.getValue(block.level).gap - 1) * em
    }

    /** [size] in sp, [line] in em of it, [gap] above it in em of note text, from src/index.css. */
    private class HeadingStyle(val size: Float, val line: Float, val gap: Float)

    private companion object {
        const val BODY_LINE = 1.65f
        const val CODE_SIZE = 0.9f
        const val BULLET = 0.248f * 19 / 17
        const val BULLET_CENTRE = 0.218f * 19 / 17
        const val BOX_CENTRE = 0.3f
        val HEADINGS = mapOf(
            HeadingLevel.ONE to HeadingStyle(32f, 1.21f, 32 / 19.2f),
            HeadingLevel.TWO to HeadingStyle(25f, 1.24f, 28 / 19.2f),
            HeadingLevel.THREE to HeadingStyle(19f, 1.33f, 24 / 19.2f),
        )

        fun Context.px(sp: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, resources.displayMetrics)
    }
}
