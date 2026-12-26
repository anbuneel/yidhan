package com.yidhan.app.share

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import android.text.Layout
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.text.style.BackgroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StrikethroughSpan
import android.text.style.TypefaceSpan
import android.text.style.UnderlineSpan
import androidx.core.graphics.withTranslation
import com.yidhan.app.R
import com.yidhan.app.renderer.expandTabs
import com.yidhan.core.notehtml.InlineStyle
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.notehtml.NoteTextAlign
import com.yidhan.core.notehtml.style
import com.yidhan.core.share.PrintedBlock
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.util.Locale
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/** A paper size in points, 72 to the inch. */
data class Paper(val width: Int, val height: Int) {
    companion object {
        private val letterCountries = setOf("US", "CA", "MX", "PH", "CL", "CO", "VE", "CR", "GT", "SV", "NI", "PA", "PR", "DO")

        /** US Letter where it is the normal paper, A4 everywhere else. */
        fun of(locale: Locale) = if (locale.country in letterCountries) Paper(612, 792) else Paper(595, 842)
    }
}

/**
 * A note laid out on pages (`NotePDF.swift`). Share as PDF and Print both use it, so what
 * prints is what is shared.
 *
 * It follows the web's print styles (`src/index.css`, `@media print`): the title at 24pt, the
 * body at 12pt, 18mm margins, black on white whatever the theme, code wrapped and highlights
 * underlined. A page never ends between a heading and the text it heads.
 *
 * Android's PDF writer has no links, so a link is underlined text and opens nothing.
 */
class NotePages private constructor(val paper: Paper, private val pages: List<List<(Canvas) -> Unit>>) {
    val count: Int get() = pages.size

    fun draw(page: Int, canvas: Canvas) = pages[page].forEach { it(canvas) }

    /** Written straight to [out]. Nothing goes through a file. */
    suspend fun writePdf(out: OutputStream) {
        val pdf = PdfDocument()
        try {
            for (index in pages.indices) {
                currentCoroutineContext().ensureActive()
                val page = pdf.startPage(PdfDocument.PageInfo.Builder(paper.width, paper.height, index + 1).create())
                draw(index, page.canvas)
                pdf.finishPage(page)
            }
            pdf.writeTo(out)
        } finally {
            pdf.close()
        }
    }

    suspend fun toPdf(): ByteArray = ByteArrayOutputStream().also { writePdf(it) }.toByteArray()

    companion object {
        suspend fun of(context: Context, title: String, document: NoteDocument, paper: Paper): NotePages {
            val writer = PageWriter(paper, PrintFonts(context))
            writer.write(title, PrintedBlock.of(document))
            return NotePages(paper, writer.pages)
        }
    }
}

/** Fixed: paper is white in both themes. */
private object Ink {
    const val TEXT = Color.BLACK
    const val QUIET = Color.DKGRAY
    const val LINE = Color.LTGRAY
    val codeFill = Color.argb(0.05f, 0f, 0f, 0f)
}

/** Fixed sizes come from the page: paper does not follow the phone's text size. */
private class PrintFonts(context: Context) {
    private val serif = listOf(R.font.piazzolla_regular, R.font.piazzolla_italic, R.font.piazzolla_semi_bold, R.font.piazzolla_semi_bold_italic)
        .map(context.resources::getFont)
    private val mono = listOf(R.font.courier_prime_regular, R.font.courier_prime_italic, R.font.courier_prime_bold, R.font.courier_prime_bold_italic)
        .map(context.resources::getFont)

    fun face(isMono: Boolean, isBold: Boolean, isItalic: Boolean): Typeface =
        (if (isMono) mono else serif)[(if (isBold) 2 else 0) + if (isItalic) 1 else 0]
}

private fun paint(size: Float, face: Typeface, color: Int = Ink.TEXT) =
    // Letters stand where the font puts them, not on whole points.
    TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).apply {
        textSize = size
        typeface = face
        this.color = color
        hinting = Paint.HINTING_OFF
    }

private fun fill(color: Int) = Paint(Paint.ANTI_ALIAS_FLAG).apply { this.color = color }

/** A block broken into lines at its width. */
private class LaidBlock(
    val layout: StaticLayout,
    val x: Float,
    val gapBefore: Float,
    val gapAfter: Float,
    /** A heading or the title: stays on the page of the text after it. */
    val leads: Boolean = false,
    val block: PrintedBlock? = null,
    val quoteBars: List<Float> = emptyList(),
) {
    val isRule get() = block?.kind == PrintedBlock.Kind.Rule
    val isCode get() = block?.kind == PrintedBlock.Kind.Code
    val height get() = if (isRule) 1f else layout.height.toFloat()
    val firstLine get() = if (isRule) 1f else layout.getLineBottom(0).toFloat()
}

private class PageWriter(private val paper: Paper, private val fonts: PrintFonts) {
    val pages = mutableListOf(mutableListOf<(Canvas) -> Unit>())
    private var y = MARGIN
    private val bottom = paper.height - MARGIN
    private val atTop get() = y <= MARGIN

    private fun draw(operation: (Canvas) -> Unit) {
        pages.last() += operation
    }

    private fun newPage() {
        pages += mutableListOf<(Canvas) -> Unit>()
        y = MARGIN
    }

    suspend fun write(title: String, blocks: List<PrintedBlock>) {
        val laid = mutableListOf<LaidBlock>()
        if (title.isNotEmpty()) {
            val text = layout(title, paint(24f, fonts.face(isMono = false, isBold = false, isItalic = false)), paper.width - 2 * MARGIN, 2f, null)
            laid += LaidBlock(text, MARGIN, gapBefore = 0f, gapAfter = 18f, leads = true)
        }
        blocks.forEachIndexed { index, block ->
            currentCoroutineContext().ensureActive()
            laid += lay(block, blocks.getOrNull(index - 1))
        }
        laid.forEachIndexed { index, block ->
            currentCoroutineContext().ensureActive()
            val previous = laid.getOrNull(index - 1)
            if (block.leads && !atTop && y + gap(previous, block) + needed(index, laid) > bottom) newPage()
            place(block, previous, if (atTop) 0f else gap(previous, block))
        }
        if (pages.size > 1) pages.forEachIndexed { index, page ->
            val number = paint(9f, fonts.face(isMono = false, isBold = false, isItalic = false), Ink.QUIET).apply { textAlign = Paint.Align.CENTER }
            page += { it.drawText("${index + 1}", paper.width / 2f, paper.height - MARGIN / 2, number) }
        }
    }

    private fun gap(previous: LaidBlock?, next: LaidBlock) = maxOf(next.gapBefore, previous?.gapAfter ?: 0f)

    /** What a heading must have room for: itself, any headings right after it, and the first line they head. */
    private fun needed(start: Int, laid: List<LaidBlock>): Float {
        var height = 0f
        for (index in start..<laid.size) {
            if (index > start) height += gap(laid[index - 1], laid[index])
            if (!laid[index].leads) return height + laid[index].firstLine
            height += laid[index].height
        }
        return height
    }

    private fun lay(block: PrintedBlock, previous: PrintedBlock?): LaidBlock {
        val kind = block.kind
        val isCode = kind == PrintedBlock.Kind.Code
        // Deep nesting stops indenting, so a block is never squeezed to nothing.
        val lists = block.listDepth.coerceAtMost(8) * LIST_INDENT
        val quotes = block.quoteDepth.coerceAtMost(4)
        val inset = if (isCode) CODE_PADDING else 0f
        val x = MARGIN + lists + quotes * QUOTE_INDENT + inset
        val (before, after) = when (kind) {
            is PrintedBlock.Kind.Heading -> (if (kind.level == 1) 20f else if (kind.level == 2) 17f else 14f) to 5f
            PrintedBlock.Kind.Paragraph -> {
                val inList = block.listDepth > 0
                (if (inList && (previous?.listDepth ?: 0) > 0) 3f else 10f) to if (inList) 3f else 10f
            }
            PrintedBlock.Kind.Code -> 14f to 14f
            PrintedBlock.Kind.Rule -> 12f to 12f
        }
        val spacing = if (kind is PrintedBlock.Kind.Heading) 2f else if (isCode) 3f else 4.5f
        return LaidBlock(
            layout(text(block), blockPaint(block), paper.width - MARGIN - x - inset, spacing, block.align),
            x, before, after, leads = kind is PrintedBlock.Kind.Heading, block,
            quoteBars = List(quotes) { MARGIN + lists + it * QUOTE_INDENT },
        )
    }

    private fun size(block: PrintedBlock) = when (val kind = block.kind) {
        is PrintedBlock.Kind.Heading -> if (kind.level == 1) 20f else if (kind.level == 2) 16.5f else 13.5f
        PrintedBlock.Kind.Code -> 10f
        PrintedBlock.Kind.Paragraph, PrintedBlock.Kind.Rule -> 12f
    }

    private fun face(block: PrintedBlock, style: InlineStyle = InlineStyle()): Typeface {
        val isCode = block.kind == PrintedBlock.Kind.Code
        return fonts.face(
            isMono = isCode || style.isCode,
            isBold = block.kind is PrintedBlock.Kind.Heading || style.isBold,
            isItalic = !isCode && (block.quoteDepth > 0 || style.isItalic),
        )
    }

    private fun blockPaint(block: PrintedBlock) = paint(size(block), face(block))

    private fun text(block: PrintedBlock): CharSequence {
        val text = SpannableStringBuilder()
        for (run in block.runs) {
            val start = text.length
            text.append(if (block.kind == PrintedBlock.Kind.Code) expandTabs(run.text) else run.text)
            fun span(what: Any) = text.setSpan(what, start, text.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            val style = run.style
            if (style.isBold || style.isItalic || style.isCode) span(TypefaceSpan(face(block, style)))
            if (style.isCode) span(RelativeSizeSpan(0.9f))
            if (style.background == InlineStyle.Background.CODE) span(BackgroundColorSpan(Ink.codeFill))
            if (block.isStruck || style.isStruck) span(StrikethroughSpan())
            // A highlight is underlined, as the web prints it: a pale fill is lost on paper.
            if (style.isUnderlined || style.link != null || style.background == InlineStyle.Background.HIGHLIGHT) span(UnderlineSpan())
        }
        // An empty paragraph is a blank line, as on screen.
        return text.ifEmpty { " " }
    }

    // Lint wants the names Android 10 gave the same justification values.
    @SuppressLint("WrongConstant")
    private fun layout(text: CharSequence, paint: TextPaint, width: Float, spacing: Float, align: NoteTextAlign?): StaticLayout {
        // The web's text starts on the left whatever its language, and Android's "normal" side follows the text.
        val isRtl = TextDirectionHeuristics.FIRSTSTRONG_LTR.isRtl(text, 0, text.length)
        val side = when (align) {
            NoteTextAlign.CENTER -> Layout.Alignment.ALIGN_CENTER
            NoteTextAlign.RIGHT -> if (isRtl) Layout.Alignment.ALIGN_NORMAL else Layout.Alignment.ALIGN_OPPOSITE
            NoteTextAlign.LEFT, NoteTextAlign.JUSTIFY, null -> if (isRtl) Layout.Alignment.ALIGN_OPPOSITE else Layout.Alignment.ALIGN_NORMAL
        }
        return StaticLayout.Builder.obtain(text, 0, text.length, paint, width.toInt())
            .setAlignment(side)
            .setTextDirection(if (isRtl) TextDirectionHeuristics.RTL else TextDirectionHeuristics.LTR)
            .setLineSpacing(spacing, 1f)
            // Room for scripts taller than Piazzolla, which come from the phone's fonts.
            .setUseLineSpacingFromFallbacks(true)
            .setJustificationMode(if (align == NoteTextAlign.JUSTIFY) Layout.JUSTIFICATION_MODE_INTER_WORD else Layout.JUSTIFICATION_MODE_NONE)
            .build()
    }

    /** Puts a block at [y], and on as many pages as it needs, a whole line at a time. */
    private fun place(block: LaidBlock, previous: LaidBlock?, gap: Float) {
        // Quote bars join across the gap between two quoted blocks on one page.
        val joins = previous != null && previous.quoteBars.isNotEmpty() && !atTop
        val gapTop = y
        y += gap
        if (block.isRule) {
            if (y + 1 > bottom) newPage()
            val top = y
            draw { it.drawRect(paper.width / 2f - 30, top, paper.width / 2f + 30, top + 0.5f, fill(Ink.LINE)) }
            y += 1
            return
        }
        val layout = block.layout
        var first = 0
        while (first < layout.lineCount) {
            if (y + layout.getLineBottom(first) - layout.getLineTop(first) > bottom && !atTop) newPage()
            val from = layout.getLineTop(first)
            var end = first + 1
            while (end < layout.lineCount && y + layout.getLineBottom(end) - from <= bottom) end++
            val height = (layout.getLineBottom(end - 1) - from).toFloat()
            val barTop = if (first == 0 && joins && !atTop) gapTop else y
            drawLines(block, first, end, y, height, barTop)
            y += height
            first = end
        }
    }

    private fun drawLines(block: LaidBlock, first: Int, end: Int, top: Float, height: Float, barTop: Float) {
        val layout = block.layout
        val isFirst = first == 0
        val isWhole = isFirst && end == layout.lineCount
        if (block.isCode) {
            val pad = CODE_PADDING * 0.75f
            val box = RectF(
                block.x - CODE_PADDING, if (isFirst) top - pad else top,
                block.x + layout.width + CODE_PADDING, top + height + if (end == layout.lineCount) pad else 0f,
            )
            draw { it.drawRect(box, fill(Ink.codeFill)) }
        }
        for (bar in block.quoteBars) draw { it.drawRect(bar, barTop, bar + 1.5f, top + height, fill(Ink.LINE)) }
        if (isFirst) block.block?.marker?.let { drawMarker(it, block, top + layout.getLineBaseline(0)) }
        val from = layout.getLineTop(first)
        draw { canvas ->
            canvas.withTranslation(block.x, top - from) {
                // Only this page's lines. Not cut at the sides, where a letter may lean out.
                if (!isWhole) clipRect(-block.x, from.toFloat(), paper.width.toFloat(), from + height)
                layout.draw(this)
            }
        }
    }

    private fun drawMarker(marker: PrintedBlock.Marker, laid: LaidBlock, baseline: Float) {
        val right = laid.x - (if (laid.isCode) CODE_PADDING else 0f) - 6
        if (marker is PrintedBlock.Marker.Checkbox) {
            val box = RectF(right - 9, baseline - 8.5f, right, baseline + 0.5f)
            val pen = fill(Ink.TEXT).apply { style = Paint.Style.STROKE }
            draw { canvas ->
                pen.strokeWidth = 0.8f
                canvas.drawRoundRect(box, 1.5f, 1.5f, pen)
                if (marker.isChecked) {
                    pen.strokeWidth = 1.1f
                    val corner = box.left + 3.9f to box.bottom - 2.2f
                    canvas.drawLine(box.left + 2, box.centerY() + 0.3f, corner.first, corner.second, pen)
                    canvas.drawLine(corner.first, corner.second, box.right - 1.9f, box.top + 2.3f, pen)
                }
            }
            return
        }
        val label = if (marker is PrintedBlock.Marker.Number) "${marker.number}." else "•"
        val paint = blockPaint(checkNotNull(laid.block)).apply { textAlign = Paint.Align.RIGHT }
        draw { it.drawText(label, right, baseline, paint) }
    }

    private companion object {
        /** 18mm, the web's `@page` margin. */
        const val MARGIN = 51f
        const val LIST_INDENT = 20f
        const val QUOTE_INDENT = 18f
        const val CODE_PADDING = 8f
    }
}
