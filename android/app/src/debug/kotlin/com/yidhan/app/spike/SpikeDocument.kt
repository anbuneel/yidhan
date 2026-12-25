package com.yidhan.app.spike

import android.text.Editable
import android.text.Spanned

/** Text, a mark mask per character, and a block per paragraph. No Android spans in it. */
internal class SpikeDocument(val text: String, val masks: IntArray, val blocks: List<Block>) {
    override fun equals(other: Any?) = other is SpikeDocument && text == other.text &&
        masks.contentEquals(other.masks) && blocks == other.blocks

    override fun hashCode() = text.hashCode()

    /** Enough HTML to see structure. K4-2 owns the real serializer. */
    fun html(): String {
        val out = StringBuilder()
        var list: Block? = null
        paragraphs().forEachIndexed { i, range ->
            val block = blocks[i]
            if (list != null && list != block) out.append(if (list == Block.BULLET) "</ul>" else "</ol>")
            if (block.isList && list != block) out.append(if (block == Block.BULLET) "<ul>" else "<ol>")
            list = block.takeIf { it.isList }
            val inner = inline(range)
            out.append(
                when (block) {
                    Block.PARAGRAPH -> "<p>$inner</p>"
                    Block.HEADING -> "<h2>$inner</h2>"
                    else -> "<li><p>$inner</p></li>"
                },
            )
        }
        list?.let { out.append(if (it == Block.BULLET) "</ul>" else "</ol>") }
        return out.toString()
    }

    /** Paragraph ranges without their terminators. A newline marked BREAK does not end one. */
    private fun paragraphs(): List<IntRange> {
        val found = mutableListOf<IntRange>()
        var start = 0
        for (i in 0..text.length) {
            if (i == text.length || (text[i] == '\n' && masks[i] and Mark.BREAK == 0)) {
                found += start until i
                start = i + 1
            }
        }
        return found
    }

    private fun inline(range: IntRange): String {
        val out = StringBuilder()
        var i = range.first
        while (i <= range.last) {
            if (masks[i] and Mark.BREAK != 0) {
                out.append("<br>")
                i++
                continue
            }
            var end = i
            while (end <= range.last && masks[end] == masks[i]) end++
            val bold = masks[i] and Mark.BOLD != 0
            val italic = masks[i] and Mark.ITALIC != 0
            if (bold) out.append("<strong>")
            if (italic) out.append("<em>")
            out.append(text.substring(i, end).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))
            if (italic) out.append("</em>")
            if (bold) out.append("</strong>")
            i = end
        }
        return out.toString()
    }

    companion object {
        /**
         * Builds a document from lines: "# " heading, "- " bullet, "1. " numbered, "|" a hard
         * break, "*" and "_" switch bold and italic. For samples and tests only.
         */
        fun of(vararg lines: String): SpikeDocument {
            val text = StringBuilder()
            val masks = mutableListOf<Int>()
            val blocks = lines.mapIndexed { i, line ->
                if (i > 0) { text.append('\n'); masks += 0 }
                val block = when {
                    line.startsWith("# ") -> Block.HEADING
                    line.startsWith("- ") -> Block.BULLET
                    line.startsWith("1. ") -> Block.ORDERED
                    else -> Block.PARAGRAPH
                }
                val skip = when (block) { Block.PARAGRAPH -> 0; Block.ORDERED -> 3; else -> 2 }
                var mask = 0
                for (c in line.drop(skip)) when (c) {
                    '*' -> mask = mask xor Mark.BOLD
                    '_' -> mask = mask xor Mark.ITALIC
                    '|' -> { text.append('\n'); masks += Mark.BREAK }
                    else -> { text.append(c); masks += mask }
                }
                block
            }
            return SpikeDocument(text.toString(), masks.toIntArray(), blocks)
        }
    }
}

// Reading and writing the spans of a live Editable.

internal fun Spanned.masks(from: Int, to: Int): IntArray {
    val out = IntArray(to - from)
    for (span in getSpans(from, to, MarkSpan::class.java)) {
        for (i in maxOf(from, getSpanStart(span)) until minOf(to, getSpanEnd(span))) {
            out[i - from] = out[i - from] or span.bit
        }
    }
    return out
}

/** Makes the marks of [from, from + masks.size) exactly [masks]. Marks outside do not move. */
internal fun Editable.setMasks(from: Int, masks: IntArray) {
    val to = from + masks.size
    val now = masks(from, to)
    for (bit in Mark.ALL) {
        if (masks.indices.all { masks[it] and bit == now[it] and bit }) continue
        // Spans that touch the range join it, so one bold run stays one span.
        val touching = getSpans(maxOf(0, from - 1), minOf(length, to + 1), MarkSpan::class.java)
            .filter { it.bit == bit }
        val left = touching.minOfOrNull { getSpanStart(it) }?.coerceAtMost(from) ?: from
        val right = touching.maxOfOrNull { getSpanEnd(it) }?.coerceAtLeast(to) ?: to
        touching.forEach(::removeSpan)
        var runStart = -1
        for (i in left..right) {
            val on = i < right && (i < from || i >= to || masks[i - from] and bit != 0)
            if (on && runStart < 0) runStart = i
            if (!on && runStart >= 0) {
                // Neither end grows by itself: EditRules decides what new text inherits.
                setSpan(MarkSpan(bit), runStart, i, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                runStart = -1
            }
        }
    }
}

internal fun Spanned.endsParagraph(i: Int) =
    this[i] == '\n' && getSpans(i, i + 1, MarkSpan::class.java).none {
        it.bit == Mark.BREAK && getSpanStart(it) <= i && getSpanEnd(it) > i
    }

internal fun Spanned.paragraphStart(at: Int): Int {
    var i = at
    while (i > 0 && !endsParagraph(i - 1)) i--
    return i
}

/** The end of the paragraph holding [at], past its terminator. */
internal fun Spanned.paragraphEnd(at: Int): Int {
    var i = at
    while (i < length) if (endsParagraph(i++)) return i
    return length
}

/** The span of the paragraph that starts at [start]. */
internal fun Spanned.blockSpanAt(start: Int): BlockSpan? =
    getSpans(start, start, BlockSpan::class.java).lastOrNull { getSpanStart(it) == start }

internal fun Spanned.blockAt(offset: Int) = blockSpanAt(paragraphStart(offset))?.block ?: Block.PARAGRAPH

/** Paragraph starts in the text, the empty last paragraph included. */
internal fun Spanned.paragraphStarts(from: Int = 0, to: Int = length): List<Int> {
    val starts = mutableListOf(from)
    for (i in from until to) if (this[i] == '\n' && endsParagraph(i)) starts += i + 1
    return starts
}

internal fun Spanned.readDocument() = SpikeDocument(
    toString(), masks(0, length), paragraphStarts().map { blockSpanAt(it)?.block ?: Block.PARAGRAPH },
)
