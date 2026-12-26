package com.yidhan.app.editor

import android.content.Context
import android.graphics.Paint
import android.graphics.Typeface
import android.util.TypedValue
import androidx.annotation.ColorInt
import com.yidhan.app.R
import com.yidhan.app.renderer.ReadingFonts
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.notehtml.HeadingLevel
import kotlin.math.roundToInt

/** The colours of the editor, from the theme. */
internal data class EditorColors(
    @field:ColorInt val text: Int,
    @field:ColorInt val heading: Int,
    @field:ColorInt val accent: Int,
    @field:ColorInt val selection: Int,
)

/**
 * How the editor draws a note: the reader's faces, sizes, line heights and gaps
 * (`NoteDocumentView.kt`), so a note looks the same read and edited. Sizes are in pixels and
 * follow the system font size. The text size in settings is for reading only, as on the iPhone.
 */
internal class EditorStyle(context: Context, var colors: EditorColors) {
    /** One em of note text. */
    val em = context.px(ReadingFonts.BODY_SP)

    /** What the view adds below every line. With it, a plain line is [BODY_LINE] em tall, an empty last one too. */
    val viewSpacing: Float

    private val sizes = HeadingLevel.entries.associateWith { context.px(HEADINGS.getValue(it).size) }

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

    /** The same face with bold or italic added. A heading is bold already, so its bold text looks the same, as in the reader. */
    fun add(paint: Paint, bold: Boolean = false, italic: Boolean = false) {
        val now = faces.indexOf(paint.typeface).coerceAtLeast(0)
        paint.typeface = faces[now or (if (bold) 1 else 0) or (if (italic) 2 else 0)]
    }

    fun size(block: EditorBlock): Float = when (block) {
        EditorBlock.Paragraph -> em
        is EditorBlock.Heading -> sizes.getValue(block.level)
    }

    /** Space above a block, on top of the 1em after every block. The first block of a note has none. */
    fun gapAbove(block: EditorBlock): Float = when (block) {
        EditorBlock.Paragraph -> 0f
        is EditorBlock.Heading -> (HEADINGS.getValue(block.level).gap - 1) * em
    }

    /** [size] in sp, [line] in em of it, [gap] above it in em of note text, from src/index.css. */
    private class HeadingStyle(val size: Float, val line: Float, val gap: Float)

    private companion object {
        const val BODY_LINE = 1.65f
        val HEADINGS = mapOf(
            HeadingLevel.ONE to HeadingStyle(32f, 1.21f, 32 / 19.2f),
            HeadingLevel.TWO to HeadingStyle(25f, 1.24f, 28 / 19.2f),
            HeadingLevel.THREE to HeadingStyle(19f, 1.33f, 24 / 19.2f),
        )

        fun Context.px(sp: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, sp, resources.displayMetrics)
    }
}
