package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableBlock
import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableInline
import com.yidhan.core.notehtml.EditableListItem
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind

// A note as the text view holds it: one string.
//
// - `\n` ends a paragraph. Each paragraph, heading, list item, code block or rule of the model is one
//   paragraph of the string, and the last one has no `\n` after it. A rule's paragraph is empty.
// - A hard break (`<br>`) is a `\n` too, with [MarkBits.BREAK] on it. Android breaks a line
//   only at `\n`, not at U+2028, which the iPhone uses (K4-1, RESULTS.md). So is each line end in a
//   code block, which has no other mark. The web turns one into the other when code becomes text.
// - Every character has a mask of marks. A `\n` that ends a paragraph has none.

/** What one paragraph of the text is. */
sealed interface EditorBlock {
    /**
     * The quotes it is in, outermost first, each by a number no other quote or list of the note has: two
     * quotes can touch, and stay two. A quote is always in one piece.
     */
    val quotes: List<Int>

    data class Paragraph(override val quotes: List<Int> = emptyList()) : EditorBlock
    data class Heading(val level: HeadingLevel, override val quotes: List<Int> = emptyList()) : EditorBlock

    /** A whole code block, all its lines. */
    data class Code(override val quotes: List<Int> = emptyList()) : EditorBlock

    /** A rule (`<hr>`). It has no text. The caret on it is the web's selected rule. */
    data class Rule(override val quotes: List<Int> = emptyList()) : EditorBlock

    /**
     * A list item. [path] is the lists it is in, outermost first and its own last. Items with the
     * same path are items of one list. An item whose path is one level longer than the item before
     * it starts a list nested in that item. [ListTree] keeps the paths a tree.
     *
     * Two items of one checklist can differ in [checked], so ask whether they share a list by [path].
     */
    data class Item(val path: List<ListLevel>, val checked: Boolean = false, override val quotes: List<Int> = emptyList()) : EditorBlock {
        init {
            require(!checked || kind == ListKind.TASK) { "only a checklist's item has a tick" }
        }

        val kind: ListKind get() = path.last().kind
        val unchecked: Item get() = if (checked) copy(checked = false) else this

        /** The item in another list. It keeps its tick only in a checklist, so a tick never comes back later. */
        fun movedTo(path: List<ListLevel>) = Item(path, checked && path.last().kind == ListKind.TASK, quotes)
    }

    /** The same block in these quotes instead of its own. */
    fun inQuotes(quotes: List<Int>): EditorBlock = when (this) {
        is Paragraph -> Paragraph(quotes)
        is Heading -> copy(quotes = quotes)
        is Code -> Code(quotes)
        is Rule -> Rule(quotes)
        is Item -> copy(quotes = quotes)
    }

    /** Whether its text can have marks and links. */
    val holdsMarks: Boolean get() = this !is Code && this !is Rule
}

/** How many of the first quotes, or lists, these two share. */
internal fun <T> List<T>.shared(other: List<T>): Int = indices.firstOrNull { it >= other.size || this[it] != other[it] } ?: size

/**
 * One list. [list] is a number no other list of the note has: two lists of one kind can touch, and
 * stay two (`<ul>…</ul><ul>…</ul>`). A list is always in one piece, with nothing but what is
 * nested in it between its items.
 */
data class ListLevel(val kind: ListKind, val list: Int) {
    val isTask: Boolean get() = kind == ListKind.TASK
}

/** Whether an item with this path is in the list [list] ends with: an item of it, or nested in one. */
fun List<ListLevel>.isIn(list: List<ListLevel>): Boolean = size >= list.size && list.indices.all { this[it] == list[it] }

/**
 * A character's marks as one number: a bit for each [EditableMark], a bit for a hard break, and
 * the number of the link it is in, which the text's [LinkTable] gives an address.
 */
object MarkBits {
    const val BREAK = 1 shl 30

    /** Where the link's number goes. Zero there is no link. */
    const val LINK = 0x1FFFFF00
    internal const val LINK_SHIFT = 8
    private val CODE = of(EditableMark.CODE)

    fun of(mark: EditableMark): Int = 1 shl mark.ordinal
    fun of(marks: Set<EditableMark>): Int = marks.fold(0) { bits, mark -> bits or of(mark) }
    fun marks(bits: Int): Set<EditableMark> = EditableMark.entries.filterTo(mutableSetOf()) { bits and of(it) != 0 }

    /**
     * [bits] with one mark or link more, as ProseMirror's `Mark.addToSet` adds it: code takes the
     * place of every other mark and of a link, nothing is added to code, and a new link takes the
     * place of the old one.
     */
    fun add(bits: Int, mark: Int): Int = when {
        mark == CODE -> bits and BREAK or CODE
        bits and CODE != 0 -> bits
        mark and LINK != 0 -> bits and LINK.inv() or mark
        else -> bits or mark
    }
}

/** The addresses of a text's links. A number, once given, always means the same address. */
class LinkTable {
    private val hrefs = mutableListOf<String>()
    private val bits = mutableMapOf<String, Int>()

    /** The [MarkBits.LINK] part of a character in a link to [href]. */
    fun bits(href: String): Int = bits.getOrPut(href) {
        hrefs += href
        (hrefs.size shl MarkBits.LINK_SHIFT).also { check(it and MarkBits.LINK == it) { "too many links" } }
    }

    /** The address of the link a character is in, or null. */
    fun href(bits: Int): String? = (bits and MarkBits.LINK).let { if (it == 0) null else hrefs[(it shr MarkBits.LINK_SHIFT) - 1] }

    /** The same marks, with the link's number [to] has for its address. */
    internal fun move(bits: Int, to: LinkTable): Int = href(bits)?.let { bits and MarkBits.LINK.inv() or to.bits(it) } ?: bits
}

/** Text with a mask for each character and a block for each paragraph: a whole note, or a few paragraphs of one. */
class EditorText(val text: String, val marks: IntArray, val blocks: List<EditorBlock>, val links: LinkTable) {
    init {
        require(marks.size == text.length)
        require(blocks.size == 1 + text.indices.count(::endsParagraph))
    }

    private fun endsParagraph(i: Int) = text[i] == '\n' && marks[i] and MarkBits.BREAK == 0

    /** The model of this text. */
    fun document(): EditableDocument {
        var start = 0
        val out = mutableListOf<EditableBlock>()
        val open = mutableListOf<OpenList>()
        val quotes = mutableListOf<OpenQuote>()
        for (block in blocks) {
            var end = start
            while (end < text.length && !endsParagraph(end)) end++
            val from = start
            start = end + 1
            val sharedQuotes = quotes.map { it.number }.shared(block.quotes)
            if (block !is EditorBlock.Item || sharedQuotes != block.quotes.size || sharedQuotes != quotes.size) open.clear()
            while (quotes.size > sharedQuotes) quotes.removeAt(quotes.lastIndex)
            for (number in block.quotes.drop(sharedQuotes)) {
                val quote = OpenQuote(number)
                (quotes.lastOrNull()?.blocks ?: out) += EditableBlock.Quote(quote.blocks)
                quotes += quote
            }
            val around = quotes.lastOrNull()?.blocks ?: out
            when (block) {
                is EditorBlock.Paragraph -> around += EditableBlock.Paragraph(inline(from, end))
                is EditorBlock.Heading -> around += EditableBlock.Heading(block.level, inline(from, end))
                is EditorBlock.Code -> around += EditableBlock.Code(text.substring(from, end))
                is EditorBlock.Rule -> around += EditableBlock.Rule
                is EditorBlock.Item -> {
                    val shared = open.map { it.level }.shared(block.path)
                    while (open.size > shared) open.removeAt(open.lastIndex)
                    if (block.path.size > shared) {
                        check(block.path.size == shared + 1) { "an item with no item around it" }
                        val list = OpenList(block.path.last())
                        val model = EditableBlock.ItemList(list.level.kind, list.items)
                        if (open.isEmpty()) around += model else open.last().nested += model
                        open += list
                    }
                    open.last().add(inline(from, end), block.checked)
                }
            }
        }
        return EditableDocument(out)
    }

    /** A quote [document] is still filling. */
    private class OpenQuote(val number: Int) {
        val blocks = mutableListOf<EditableBlock>()
    }

    /** A list [document] is still filling. */
    private class OpenList(val level: ListLevel) {
        val items = mutableListOf<EditableListItem>()

        /** The lists nested in the last item. */
        var nested = mutableListOf<EditableBlock.ItemList>()

        fun add(content: List<EditableInline>, checked: Boolean) {
            nested = mutableListOf()
            items += EditableListItem(content, nested, checked)
        }
    }

    private fun inline(from: Int, to: Int): List<EditableInline> = buildList {
        var i = from
        while (i < to) {
            val marks = MarkBits.marks(marks[i])
            val link = links.href(this@EditorText.marks[i])
            if (text[i] == '\n') {
                add(EditableInline.HardBreak(marks, link))
                i++
                continue
            }
            val start = i
            while (i < to && text[i] != '\n' && this@EditorText.marks[i] == this@EditorText.marks[start]) i++
            add(EditableInline.Text(text.substring(start, i), marks, link))
        }
    }

    override fun equals(other: Any?) =
        other is EditorText && text == other.text && blocks == other.blocks && marks.indices.all {
            (marks[it] xor other.marks[it]) and MarkBits.LINK.inv() == 0 && links.href(marks[it]) == other.links.href(other.marks[it])
        }

    override fun hashCode() = text.hashCode()

    companion object {
        /** The text of a note [openNote] opened. One with no blocks is one empty paragraph here. Its addresses go into [links]. */
        fun of(document: EditableDocument, links: LinkTable = LinkTable()): EditorText {
            val text = StringBuilder()
            val marks = mutableListOf<Int>()
            fun add(piece: String, mask: Int) {
                text.append(piece)
                repeat(piece.length) { marks += mask }
            }
            fun addAll(content: List<EditableInline>) {
                for (node in content) {
                    val bits = MarkBits.of(node.marks) or (node.link?.let(links::bits) ?: 0)
                    when (node) {
                        is EditableInline.Text -> add(node.text, bits)
                        is EditableInline.HardBreak -> add("\n", bits or MarkBits.BREAK)
                    }
                }
            }
            val blocks = mutableListOf<EditorBlock>()
            fun paragraph(block: EditorBlock, content: List<EditableInline>) {
                if (blocks.isNotEmpty()) add("\n", 0)
                blocks += block
                addAll(content)
            }
            var last = 0
            fun list(list: EditableBlock.ItemList, around: List<ListLevel>, quotes: List<Int>) {
                val path = around + ListLevel(list.kind, ++last)
                for (item in list.items) {
                    paragraph(EditorBlock.Item(path, item.checked, quotes), item.content)
                    item.lists.forEach { list(it, path, quotes) }
                }
            }
            fun addBlocks(all: List<EditableBlock>, quotes: List<Int>) {
                for (block in all) {
                    when (block) {
                        is EditableBlock.Paragraph -> paragraph(EditorBlock.Paragraph(quotes), block.content)
                        is EditableBlock.Heading -> paragraph(EditorBlock.Heading(block.level, quotes), block.content)
                        is EditableBlock.ItemList -> list(block, emptyList(), quotes)
                        is EditableBlock.Quote -> addBlocks(block.blocks, quotes + ++last)
                        is EditableBlock.Code -> {
                            paragraph(EditorBlock.Code(quotes), emptyList())
                            text.append(block.text)
                            for (char in block.text) marks += if (char == '\n') MarkBits.BREAK else 0
                        }
                        EditableBlock.Rule -> paragraph(EditorBlock.Rule(quotes), emptyList())
                    }
                }
            }
            addBlocks(document.blocks, emptyList())
            return EditorText(text.toString(), marks.toIntArray(), blocks.ifEmpty { listOf(EditorBlock.Paragraph()) }, links)
        }
    }
}
