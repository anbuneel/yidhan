package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.forEachMatch

/**
 * What a paste puts into the note: paragraphs, headings, list items, quotes, code blocks and rules, with text and hard
 * breaks in the editor's marks and in links [LinkHref] allows, and nothing else. Fonts, colours,
 * images and attributes have no place in it, so they cannot reach the note.
 *
 * The rules are what the web stores after the same paste, kept to what the editor holds
 * (`EditorPaste.swift`). `EditorListCorpusTest` replays the web's own results.
 */
class PasteSlice internal constructor(
    internal val blocks: List<Block>,
    internal val links: LinkTable,
    /**
     * All of its text as Tiptap's link-on-paste reads it, before the rules for marks. When that is one
     * address, a paste over selected words links them. Null for Markdown, which never does.
     */
    internal val address: String? = null,
) {
    /** There is nothing to paste: only an image, for example. */
    val isEmpty: Boolean get() = blocks.isEmpty()

    /** The blocks as a tree, their links with the numbers [into] has. */
    internal fun tree(into: LinkTable): TreeNode {
        val marks = blocks.flatMapIndexed { i, block -> (if (i > 0) listOf(0) else emptyList()) + block.marks.map { links.move(it, into) } }
        return EditorText(blocks.joinToString("\n") { it.text }, marks.toIntArray(), blocks.map { it.block }, into).tree().withoutNumbers()
    }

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
        fun of(html: String?, text: String?, marks: PasteMarks): PasteSlice {
            if (marks.isInCode && !text.isNullOrEmpty()) return ofCode(text, marks.links)
            if (html != null && html.any { !NoteValidation.isEcmaScriptWhitespace(it) }) {
                val copy = EditorHtml.contextOf(html)
                val read = PasteHtmlReader.read(html, marks.links, keepSpaces = copy != null, copy)
                val blocks = if (copy != null) read else PasteMarkRules.apply(read, marks.links)
                // An image alone brings nothing, unless the clipboard has words for it.
                if (blocks.isNotEmpty() || text.orEmpty().all(NoteValidation::isEcmaScriptWhitespace)) return slice(blocks, marks.links, textOf(read))
            }
            val lines = text.orEmpty().withPlainLineEnds()
            if (!PasteMarkdown.looksLikeMarkdown(lines)) return ofPlainText(lines, marks)
            return slice(PasteHtmlReader.read(PasteMarkdown.toHtml(lines), marks.links, keepSpaces = true), marks.links, null)
        }

        /** Text as it is, for "Paste as plain text" too. A run of line breaks ends one paragraph. */
        fun ofPlainText(text: String, marks: PasteMarks): PasteSlice {
            if (text.isEmpty()) return PasteSlice(emptyList(), marks.links)
            if (marks.isInCode) return ofCode(text, marks.links)
            val blocks = text.withPlainLineEnds().split(BLANK_LINES)
                .map { Block(EditorBlock.Paragraph(), it.withWholeCharacters(), IntArray(it.length) { marks.bits }) }
            return slice(PasteMarkRules.apply(blocks, marks.links), marks.links, textOf(blocks))
        }

        /** Into a code block the text goes as it is, tabs and empty lines too. */
        private fun ofCode(text: String, links: LinkTable): PasteSlice {
            val code = text.withPlainLineEnds().withWholeCharacters()
            return PasteSlice(listOf(Block(EditorBlock.Code(), code, IntArray(code.length) { if (code[it] == '\n') MarkBits.BREAK else 0 })), links)
        }

        private fun textOf(blocks: List<Block>) = blocks.joinToString("") { it.text }

        private fun slice(blocks: List<Block>, links: LinkTable, address: String?) = PasteSlice(
            blocks.map { block -> Block(block.block, block.text, IntArray(block.marks.size) { block.marks[it] and PasteMarkRules.CODE_BLOCK.inv() }) }, links, address,
        )
    }
}

/** The marks plain text takes where it is pasted, from [EditorEngine.pasteMarks]. With none, plain. In a code block a paste is always its plain text. */
class PasteMarks internal constructor(internal val bits: Int, internal val links: LinkTable, internal val isInCode: Boolean = false) {
    constructor() : this(0, LinkTable())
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
 * The web's paste rules for marks (Tiptap's `markPasteRule`): `==x==`, `~~x~~`, `*x*`, `_x_`,
 * `` `x` ``, `**x**` and `__x__` lose their markers and take the mark, and an address becomes a link.
 * They run on pasted HTML and plain text, not on Markdown, each over the whole paste on the result
 * of the one before, and never on a code block.
 *
 * Code holds no other mark. A rule that finds its markers on code does nothing in the whole paste, as
 * in Tiptap, so `<code>__init__</code>` keeps its letters. The rule for code itself always runs.
 */
internal object PasteMarkRules {
    /** On the text of a pasted code block. Never in a note: a finished [PasteSlice] has none. */
    const val CODE_BLOCK = 1 shl 29
    private val CODE = MarkBits.of(EditableMark.CODE)

    /** JavaScript's `\s`, spelled out: Android's `\s` differs from the JVM's. */
    const val SPACE = "\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF"

    /** The first group of [pattern] is the markers, each [length] long, and what is between them. */
    private class Rule(val length: Int, mark: EditableMark, val pattern: Regex) {
        val bit = MarkBits.of(mark)
    }

    private fun rule(marker: String, mark: EditableMark): Rule {
        val c = marker.take(1)
        val m = "[$c]".repeat(marker.length)
        return Rule(marker.length, mark, Regex("(?:^|[$SPACE])($m(?![$SPACE]+$m)([^$c]+)$m(?![$SPACE]+$m))"))
    }

    private val rules = listOf(
        rule("==", EditableMark.HIGHLIGHT), rule("~~", EditableMark.STRIKE), rule("*", EditableMark.ITALIC), rule("_", EditableMark.ITALIC),
        Rule(1, EditableMark.CODE, Regex("(`[^`]+`)(?!`)")), rule("**", EditableMark.BOLD), rule("__", EditableMark.BOLD),
    )

    fun apply(blocks: List<PasteSlice.Block>, links: LinkTable): List<PasteSlice.Block> =
        link(rules.fold(blocks, ::apply), links)

    /** What a rule reads: a hard break is U+FFFC, as in Tiptap, so no space. A code block is not read. */
    private val PasteSlice.Block.readable: String
        get() = if (marks.any { it and CODE_BLOCK != 0 }) "" else text.replace('\n', '\uFFFC')

    private fun apply(blocks: List<PasteSlice.Block>, rule: Rule): List<PasteSlice.Block> {
        val found = blocks.map { block ->
            val text = block.readable
            buildList {
                // A second backtick before the first one is no code. The rule goes on after that match.
                text.forEachMatch(rule.pattern) { if (rule.bit != CODE || it.start() == 0 || text[it.start() - 1] != '`') add(it.start(1) until it.end(1)) }
            }
        }
        val isOnCode = blocks.zip(found).any { (block, ranges) ->
            ranges.any { range -> (range.first + rule.length..range.last).any { block.marks[it] and CODE != 0 } }
        }
        if (isOnCode && rule.bit != CODE) return blocks
        return blocks.zip(found) { block, ranges -> if (ranges.isEmpty()) block else mark(block, ranges, rule) }
    }

    /** Link's rule, the last one: each address in the text becomes a link to itself. */
    private fun link(blocks: List<PasteSlice.Block>, links: LinkTable): List<PasteSlice.Block> {
        val found = blocks.map { block -> Linkify.find(block.readable).mapNotNull { link -> EditorLinks.addressOf(link)?.let { link to it } } }
        if (blocks.zip(found).any { (block, all) -> all.any { (link, _) -> (link.start until link.end).any { block.marks[it] and CODE != 0 } } }) return blocks
        return blocks.zip(found) { block, all ->
            val marks = block.marks.copyOf()
            for ((link, href) in all) for (i in link.start until link.end) marks[i] = MarkBits.add(marks[i], links.bits(href))
            PasteSlice.Block(block.block, block.text, marks)
        }
    }

    private fun mark(block: PasteSlice.Block, ranges: List<IntRange>, rule: Rule): PasteSlice.Block {
        val text = StringBuilder()
        val marks = mutableListOf<Int>()
        var next = 0
        fun copy(until: Int, bit: Int) {
            for (i in next until until) {
                text.append(block.text[i])
                marks += if (bit == 0) block.marks[i] else MarkBits.add(block.marks[i], bit)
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
