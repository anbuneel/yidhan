package com.yidhan.app.editor

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.util.TypedValue
import androidx.annotation.ColorInt
import com.yidhan.app.R
import com.yidhan.app.renderer.ReadingFonts
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.ListLevel
import com.yidhan.core.editor.Place
import com.yidhan.core.editor.QuoteLevel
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
    /** Behind a code block, too. */
    @field:ColorInt val code: Int,
    /** The words of a quote, and the bar beside it. */
    @field:ColorInt val quote: Int,
    @field:ColorInt val quoteBar: Int,
    /** Around a code block, and a rule. */
    @field:ColorInt val line: Int,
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

    /** How the letters of a block are set. A list's items are set as a paragraph is, there or in a quote. */
    private enum class Letters { BODY, QUOTE, CODE, H1, H2, H3 }

    private fun letters(block: EditorBlock): Letters = when (block) {
        is EditorBlock.Heading -> when (block.level) {
            HeadingLevel.ONE -> Letters.H1
            HeadingLevel.TWO -> Letters.H2
            HeadingLevel.THREE -> Letters.H3
        }
        is EditorBlock.Code -> Letters.CODE
        is EditorBlock.Rule -> Letters.BODY
        is EditorBlock.Paragraph, is EditorBlock.Item -> if (block.isQuoted) Letters.QUOTE else Letters.BODY
    }

    private val codeFaces = listOf(R.font.courier_prime_regular, R.font.courier_prime_bold).map(context.resources::getFont)
    private val quoteSize = context.px(QUOTE_SP) * scale
    private val codeSize = context.px(CODE_SP) * scale
    private val lines: Map<Letters, Line>

    init {
        val plain = Paint().apply { typeface = face; textSize = em }.fontMetricsInt
        viewSpacing = BODY_LINE * em - (plain.descent - plain.ascent)
        fun line(face: Typeface, size: Float, height: Float): Line {
            val letters = Paint().apply { typeface = face; textSize = size }.fontMetrics
            // A heading's line is shorter than its face, so the same is cut above and below.
            val change = size * height - viewSpacing - (letters.descent - letters.ascent)
            return Line((letters.ascent - change / 2).roundToInt(), (letters.descent + change / 2).roundToInt())
        }
        lines = mapOf(
            Letters.BODY to Line(plain.ascent, plain.descent),
            Letters.QUOTE to line(faces[2], quoteSize, QUOTE_LINE),
            Letters.CODE to line(codeFaces[0], codeSize, CODE_LINE),
        ) + HeadingLevel.entries.associate { letters(EditorBlock.Heading(it)) to line(faces[1], sizes.getValue(it), HEADINGS.getValue(it).line) }
    }

    /**
     * The same for every line of a block, whatever is in it, as on the web. Android's own
     * height would grow by two pixels where a bold word ends a paragraph: it measures the
     * `\n` after it in another font.
     */
    fun line(block: EditorBlock): Line = lines.getValue(letters(block))

    // Lists: the reader's column, gap, disc and box (ListViews.kt), with its caps for large text sizes.

    private val density = context.resources.displayMetrics.density
    private val markerGap = minOf(em * 5 / 19.2f, 8 * density).roundToInt()
    private val boxGap = minOf(em * 8 / 19.2f, 10 * density).roundToInt()

    /** The side of a task box. */
    val boxSize = em * 17.6f / 19.2f

    /** Between a marker and its text. */
    fun markerGap(kind: ListKind) = if (kind == ListKind.TASK) boxGap else markerGap

    /** The furthest an item's text goes, so that it keeps some width however deep it is. The view sets it from its own width. */
    var maxIndent = Int.MAX_VALUE

    fun fitIndents(width: Int) {
        maxIndent = (width - 96 * density).roundToInt().coerceAtLeast(0)
    }

    private val indent = minOf(em * 20 / 19.2f, 28 * density).roundToInt()

    /** Digits of one width, so "10." and "11." line up. */
    private val marker = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = face; textSize = em; fontFeatureSettings = "tnum" }
    private val numberWidths = mutableMapOf<Int, Int>()

    /** How far the last of [places], a list with this many [items] or a quote, sets in what it holds from what is around it. */
    fun indent(places: List<Place>, items: Int): Int = when ((places.last() as? ListLevel)?.kind) {
        null -> quoteIndent
        ListKind.BULLET -> itemIndent(0)
        ListKind.ORDERED -> itemIndent("$items".length)
        // A checklist inside another is set in once more, as in the reader.
        ListKind.TASK -> boxSize.roundToInt() + boxGap + if (places.dropLast(1).any(::isTask)) indent else 0
    }

    private fun isTask(place: Place) = place is ListLevel && place.isTask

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

    /** Inline code, as the reader shows it: a little smaller than the text around it, and bold in a heading. */
    fun makeCode(paint: Paint) {
        paint.typeface = codeFaces[faces.indexOf(paint.typeface).coerceAtLeast(0) and 1]
        paint.textSize *= CODE_SIZE
    }

    /** The size and face of a block's own letters, before its marks. */
    fun setLetters(paint: Paint, block: EditorBlock) {
        paint.textSize = size(block)
        when (letters(block)) {
            Letters.BODY -> Unit
            Letters.QUOTE -> add(paint, italic = true)
            Letters.CODE -> paint.typeface = codeFaces[0]
            Letters.H1, Letters.H2, Letters.H3 -> add(paint, bold = true)
        }
    }

    /** The colour of a block's words, or null for the note's own. */
    fun color(block: EditorBlock): Int? = when (letters(block)) {
        Letters.BODY, Letters.CODE -> null
        Letters.QUOTE -> colors.quote
        Letters.H1, Letters.H2, Letters.H3 -> colors.heading
    }

    fun size(block: EditorBlock): Float = when (letters(block)) {
        Letters.BODY -> em
        Letters.QUOTE -> quoteSize
        Letters.CODE -> codeSize
        Letters.H1, Letters.H2, Letters.H3 -> sizes.getValue((block as EditorBlock.Heading).level)
    }

    // Quotes, code blocks and rules: the reader's bar, box and hairline (NoteDocumentView.kt).

    /** How far a quote sets in what it holds. */
    private val quoteIndent = (24 * density).roundToInt()

    /** Between a code block's box and its text. */
    private val codeSide = (20 * density).roundToInt()
    private val codeTop = (16 * density).roundToInt()

    /** Above the first line of [block] and below its last one, inside its box. */
    fun boxPadding(block: EditorBlock): Int = if (block is EditorBlock.Code) codeTop else 0

    /** How far the block's own box sets its text in. */
    fun boxIndent(block: EditorBlock): Int = if (block is EditorBlock.Code) codeSide else 0

    private val framePaint = Paint(Paint.ANTI_ALIAS_FLAG)

    /**
     * Draws what is around [block]: a bar for each quote it is in, a code block's box, a rule's line. Its
     * lines reach from [top] to [bottom]. Each bar goes on to [above] or [below] when the block
     * there is in the same quote. [dir] is -1 where the text runs from the right. In a ticked item it all fades.
     */
    fun drawFrame(canvas: Canvas, block: EditorBlock, place: BlockSpan.Place, width: Int, dir: Int, above: Float, top: Float, bottom: Float, below: Float) {
        fun x(fromEdge: Float) = if (dir > 0) fromEdge else width - fromEdge
        fun box(from: Float, to: Float, top: Float, bottom: Float) = RectF(minOf(x(from), x(to)), top, maxOf(x(from), x(to)), bottom)
        framePaint.style = Paint.Style.FILL
        framePaint.color = faded(colors.quoteBar, place.tickedAround)
        place.bars.forEachIndexed { level, bar ->
            val left = minOf(bar, maxIndent).toFloat()
            canvas.drawRect(box(left, left + 2 * density, if (level < place.quotesAbove) above else top, if (level < place.quotesBelow) below else bottom), framePaint)
        }
        val left = minOf(place.indent - boxIndent(block), maxIndent).toFloat()
        when (block) {
            is EditorBlock.Code -> {
                val area = box(left, width.toFloat(), top, bottom)
                framePaint.color = faded(colors.code, place.tickedAround)
                canvas.drawRoundRect(area, 8 * density, 8 * density, framePaint)
                framePaint.style = Paint.Style.STROKE
                framePaint.strokeWidth = density
                framePaint.color = faded(colors.line, place.tickedAround)
                area.inset(density / 2, density / 2)
                canvas.drawRoundRect(area, 7.5f * density, 7.5f * density, framePaint)
            }
            is EditorBlock.Rule -> {
                val half = minOf(96 * density, width - left) / 2
                val middle = (left + width) / 2
                val line = ((top + bottom) / 2).roundToInt().toFloat()
                framePaint.color = faded(colors.line, place.tickedAround)
                canvas.drawRect(box(middle - half, middle + half, line, line + density), framePaint)
            }
            else -> Unit
        }
    }

    /** The usual space below a block. */
    val blockGap = em.roundToInt()

    /**
     * The space below [block] when [next] comes after it: the larger of the margins of the two blocks, quotes
     * or lists that meet there, as in CSS. It is at least 1em outside every quote and list, and between two
     * items at least the space of an item.
     */
    fun gapBetween(block: EditorBlock, next: EditorBlock): Int {
        val shared = block.places.zip(next.places).takeWhile { (a, b) -> a == b }.size
        // What is directly in the innermost quote, list or note that holds both.
        val above = block.places.getOrNull(shared)
        val below = next.places.getOrNull(shared)
        val least = when {
            shared == 0 -> 1f
            next is EditorBlock.Item && next.places.size == shared -> if (next.kind == ListKind.TASK) TASK_ITEM_GAP else ITEM_GAP
            else -> 0f
        }
        val margin = maxOf(
            least,
            if (above != null) margin(above, block.places.take(shared)) else if (block is EditorBlock.Heading) HEADING_GAP_BELOW else margin(block),
            if (below != null) margin(below, next.places.take(shared)) else if (next is EditorBlock.Heading) HEADINGS.getValue(next.level).gap else margin(next),
        )
        // A rule has a line of its own here, and its hairline is in the middle of that.
        val inLines = listOf(block, next).count { it is EditorBlock.Rule } * BODY_LINE / 2
        return (maxOf(0f, margin - inLines) * em - gapAbove(next)).roundToInt()
    }

    /** The margin of a quote or a list. It is smaller for a checklist inside another. */
    private fun margin(place: Place, around: List<Place>): Float = when {
        place is QuoteLevel -> QUOTE_GAP
        isTask(place) && around.any(::isTask) -> 4 / 19.2f
        else -> 12 / 19.2f
    }

    private fun margin(block: EditorBlock): Float = when (block) {
        is EditorBlock.Paragraph, is EditorBlock.Heading, is EditorBlock.Item -> 0f
        is EditorBlock.Code -> 20 / 19.2f
        is EditorBlock.Rule -> 40 / 19.2f
    }

    /** Space above a block, on top of the 1em after every block. The first block of a note has none. */
    fun gapAbove(block: EditorBlock): Float = when (block) {
        is EditorBlock.Paragraph, is EditorBlock.Item, is EditorBlock.Code, is EditorBlock.Rule -> 0f
        is EditorBlock.Heading -> (HEADINGS.getValue(block.level).gap - 1) * em
    }

    /** [size] in sp, [line] in em of it, [gap] above it in em of note text, from src/index.css. */
    private class HeadingStyle(val size: Float, val line: Float, val gap: Float)

    private companion object {
        const val BODY_LINE = 1.65f
        const val QUOTE_SP = 19f
        const val QUOTE_LINE = 1.54f
        const val QUOTE_GAP = 28 / 19.2f
        const val ITEM_GAP = 4 / 19.2f
        const val TASK_ITEM_GAP = 5.6f / 19.2f
        const val CODE_SP = 15f
        const val CODE_LINE = 1.66f
        const val HEADING_GAP_BELOW = 8 / 19.2f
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
