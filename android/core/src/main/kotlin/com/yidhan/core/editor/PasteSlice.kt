package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.forEachMatch

/**
 * What a paste puts into the note: paragraphs, headings and list items, with text and hard
 * breaks in bold and italic, and nothing else. Fonts, colours, links, images and attributes have
 * no place in it, so they cannot reach the note.
 *
 * The rules are what the web stores after the same paste, kept to what the editor holds
 * (`EditorPaste.swift`). `EditorListCorpusTest` replays the web's own results.
 */
class PasteSlice internal constructor(internal val blocks: List<Block>) {
    /** There is nothing to paste: only an image, for example. */
    val isEmpty: Boolean get() = blocks.isEmpty()

    /** One paragraph. A `\n` in [text] has [MarkBits.BREAK]. A list's number holds only inside the slice. */
    internal class Block(val block: EditorBlock, val text: String, val marks: IntArray) {
        init {
            require(marks.size == text.length)
        }
    }

    companion object {
        private val BLANK_LINES = Regex("\n+")

        /**
         * What the clipboard holds: its HTML when there is something in it, else its text. Text
         * that looks like Markdown is read as Markdown, as on the web. [marks] is what
         * [EditorEngine.pasteMarks] gives. HTML from this editor or the web's is read exactly: its
         * spaces and breaks stay, and `*x*` in it is text.
         */
        fun of(html: String?, text: String?, marks: Int): PasteSlice {
            if (html != null && html.any { !NoteValidation.isEcmaScriptWhitespace(it) }) {
                val copy = EditorHtml.contextOf(html)
                val blocks = if (copy != null) PasteHtmlReader.read(html, keepSpaces = true, copy)
                else PasteMarkRules.apply(PasteHtmlReader.read(html, keepSpaces = false))
                // An image alone brings nothing, unless the clipboard has words for it.
                if (blocks.isNotEmpty() || text.orEmpty().all(NoteValidation::isEcmaScriptWhitespace)) return slice(blocks)
            }
            val lines = text.orEmpty().withPlainLineEnds()
            if (!PasteMarkdown.looksLikeMarkdown(lines)) return ofPlainText(lines, marks)
            return slice(PasteHtmlReader.read(PasteMarkdown.toHtml(lines), keepSpaces = true))
        }

        /** Text as it is, for "Paste as plain text" too. A run of line breaks ends one paragraph. */
        fun ofPlainText(text: String, marks: Int): PasteSlice {
            if (text.isEmpty()) return PasteSlice(emptyList())
            val blocks = text.withPlainLineEnds().split(BLANK_LINES)
                .map { Block(EditorBlock.Paragraph, it.withWholeCharacters(), IntArray(it.length) { marks }) }
            return slice(PasteMarkRules.apply(blocks))
        }

        private fun slice(blocks: List<Block>) = PasteSlice(
            blocks.map { block -> Block(block.block, block.text, IntArray(block.marks.size) { block.marks[it] and PasteMarkRules.CODE.inv() }) },
        )
    }
}

/** Windows and old Mac line ends as `\n`. A `\r` in a note would be saved as a space. */
fun String.withPlainLineEnds(): String = if ('\r' in this) replace("\r\n", "\n").replace('\r', '\n') else this

/** Half an emoji as U+FFFD. A note that holds one cannot be saved. */
internal fun String.withWholeCharacters(): String {
    fun isHalf(i: Int) = this[i].isHighSurrogate() && getOrNull(i + 1)?.isLowSurrogate() != true ||
        this[i].isLowSurrogate() && getOrNull(i - 1)?.isHighSurrogate() != true
    if (indices.none(::isHalf)) return this
    return String(CharArray(length) { if (isHalf(it)) '\uFFFD' else this[it] })
}

/**
 * The web's paste rules for marks (Tiptap's `markPasteRule`): `*x*`, `_x_`, `**x**` and `__x__`
 * lose their markers and take the mark. They run on pasted HTML and plain text, not on Markdown,
 * each over the whole paste on the result of the one before.
 *
 * The web has rules for highlight, strikethrough and code too. The editor cannot hold those
 * marks yet, so their markers stay as text.
 */
internal object PasteMarkRules {
    /** On text that was `<code>` in pasted HTML. Never in a note: a finished [PasteSlice] has none. */
    const val CODE = 1 shl 29

    /** JavaScript's `\s`, spelled out: Android's `\s` differs from the JVM's. */
    const val SPACE = "\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"

    private class Rule(marker: String, mark: EditableMark) {
        val length = marker.length
        val bit = MarkBits.of(mark)
        private val c = marker.take(1)
        private val m = "[$c]".repeat(length)
        val pattern = Regex("(?:^|[$SPACE])($m(?![$SPACE]+$m)([^$c]+)$m(?![$SPACE]+$m))")
    }

    private val rules = listOf(
        Rule("*", EditableMark.ITALIC), Rule("_", EditableMark.ITALIC), Rule("**", EditableMark.BOLD), Rule("__", EditableMark.BOLD),
    )

    fun apply(blocks: List<PasteSlice.Block>): List<PasteSlice.Block> =
        rules.fold(blocks, ::apply)

    private fun apply(blocks: List<PasteSlice.Block>, rule: Rule): List<PasteSlice.Block> {
        // A hard break reads as U+FFFC, as in Tiptap, so no space.
        val found = blocks.map { block ->
            buildList { block.text.replace('\n', '\uFFFC').forEachMatch(rule.pattern) { add(it.start(1) until it.end(1)) } }
        }
        // `<code>__init__</code>` is not bold. Tiptap then drops the rule for the whole paste.
        val inCode = blocks.zip(found).any { (block, ranges) -> ranges.any { range -> range.any { block.marks[it] and CODE != 0 } } }
        if (inCode) return blocks
        return blocks.zip(found) { block, ranges -> if (ranges.isEmpty()) block else mark(block, ranges, rule) }
    }

    private fun mark(block: PasteSlice.Block, ranges: List<IntRange>, rule: Rule): PasteSlice.Block {
        val text = StringBuilder()
        val marks = mutableListOf<Int>()
        var next = 0
        fun copy(until: Int, bit: Int) {
            for (i in next until until) {
                text.append(block.text[i])
                marks += block.marks[i] or bit
            }
        }
        for (range in ranges) {
            copy(range.first, 0)
            next = range.first + rule.length
            copy(range.last + 1 - rule.length, rule.bit)
            next = range.last + 1
        }
        copy(block.text.length, 0)
        return PasteSlice.Block(block.block, text.toString(), marks.toIntArray())
    }
}
