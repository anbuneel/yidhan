package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableBlock
import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableInline
import com.yidhan.core.notehtml.EditableListItem
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteTextAlign

// A note as the text view holds it: one string.
//
// - `\n` ends a paragraph. Each paragraph, heading, code block or rule of the model is one
//   paragraph of the string, and the last one has no `\n` after it. A rule's paragraph is empty.
// - A hard break (`<br>`) is a `\n` too, with [MarkBits.BREAK] on it. Android breaks a line
//   only at `\n`, not at U+2028, which the iPhone uses (K4-1, RESULTS.md). So is each line end in a
//   code block, which has no other mark. The web turns one into the other when code becomes text.
// - Every character has a mask of marks. A `\n` that ends a paragraph has none.

/** One quote or list a paragraph is in. The [number] is one no other quote or list of the note has: two that touch stay two. */
sealed interface Place {
    val number: Int
}

/** A quote. */
data class QuoteLevel(override val number: Int) : Place

/** A list. The paragraph is in the last item of it that started. */
data class ListLevel(val kind: ListKind, override val number: Int) : Place {
    val isTask: Boolean get() = kind == ListKind.TASK
}

/** What one paragraph of the text is. */
sealed interface EditorBlock {
    /**
     * The quotes and lists it is in, outermost first. Paragraphs with the same places are in the same
     * quote, or in one list, where each [Item] starts a new item and any other block goes on in the item
     * before it. A quote or a list is always in one piece.
     */
    val places: List<Place>

    /** Null for the usual one, at the start of the line. */
    val align: NoteTextAlign? get() = null

    data class Paragraph(override val places: List<Place> = emptyList(), override val align: NoteTextAlign? = null) : EditorBlock
    data class Heading(val level: HeadingLevel, override val places: List<Place> = emptyList(), override val align: NoteTextAlign? = null) : EditorBlock

    /** A whole code block, all its lines. */
    data class Code(override val places: List<Place> = emptyList()) : EditorBlock

    /** A rule (`<hr>`). It has no text. The caret on it is the web's selected rule. */
    data class Rule(override val places: List<Place> = emptyList()) : EditorBlock

    /** The paragraph a list's item starts with, which has the marker. The last of its [places] is its list. */
    data class Item(override val places: List<Place>, val checked: Boolean = false, override val align: NoteTextAlign? = null) : EditorBlock {
        init {
            require(places.lastOrNull() is ListLevel) { "an item is in a list" }
            require(!checked || kind == ListKind.TASK) { "only a checklist's item has a tick" }
        }

        val list: ListLevel get() = places.last() as ListLevel
        val kind: ListKind get() = list.kind
    }

    /** Whether its text can have marks and links. */
    val holdsMarks: Boolean get() = this !is Code && this !is Rule

    /** Whether it can be aligned. */
    val holdsAlign: Boolean get() = holdsMarks

    val isQuoted: Boolean get() = places.any { it is QuoteLevel }

    /** The list it is in, or null: the innermost one, whether it starts an item or not. */
    val innerList: ListKind? get() = places.lastOrNull { it is ListLevel }?.let { (it as ListLevel).kind }
}

/** How many of the first ones these two share. */
internal fun <T> List<T>.shared(other: List<T>): Int = indices.firstOrNull { it >= other.size || this[it] != other[it] } ?: size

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
    fun document(): EditableDocument = EditableDocument(tree().content.map(::blockOf))

    /** Where each paragraph starts. */
    internal fun starts(): List<Int> = listOf(0) + text.indices.filter(::endsParagraph).map { it + 1 }

    /** The paragraphs from [from] until [to]. [starts] is what [starts] gives. */
    internal fun paragraphs(starts: List<Int>, from: Int, to: Int): EditorText {
        val end = if (to == starts.size) text.length else starts[to] - 1
        return EditorText(text.substring(starts[from], end), marks.copyOfRange(starts[from], end), blocks.subList(from, to), links)
    }

    /** Whether paragraph [i] has the same letters and marks as paragraph [j] of [other], whose links have the same numbers. */
    internal fun isParagraphSame(starts: List<Int>, i: Int, other: EditorText, otherStarts: List<Int>, j: Int): Boolean {
        fun EditorText.end(starts: List<Int>, i: Int) = if (i == starts.lastIndex) text.length else starts[i + 1] - 1
        val length = end(starts, i) - starts[i]
        if (length != other.end(otherStarts, j) - otherStarts[j]) return false
        return (0 until length).all { text[starts[i] + it] == other.text[otherStarts[j] + it] && marks[starts[i] + it] == other.marks[otherStarts[j] + it] }
    }

    /** This and then [after], as paragraphs of their own. */
    internal operator fun plus(after: EditorText) = EditorText(text + "\n" + after.text, marks + 0 + after.marks, blocks + after.blocks, links)

    /** The same as a tree. The quotes and lists have the numbers of their [Place]s. */
    internal fun tree(): TreeNode {
        class Open(val kind: NodeKind, val number: Int = 0, val checked: Boolean = false) {
            val content = mutableListOf<TreeNode>()
        }
        val open = mutableListOf(Open(NodeKind.DOC))
        // Where each open place is in [open]. After a list there comes the item that is open in it.
        val depths = mutableListOf<Int>()
        fun closeTo(size: Int) {
            while (open.size > size) open.removeAt(open.lastIndex).let { open.last().content += TreeNode(it.kind, it.content, it.number, it.checked) }
        }
        var start = 0
        var last = emptyList<Place>()
        for (block in blocks) {
            var end = start
            while (end < text.length && !endsParagraph(end)) end++
            val shared = last.shared(block.places)
            val item = block as? EditorBlock.Item
            closeTo(
                when {
                    shared == 0 -> 1
                    last[shared - 1] is QuoteLevel || shared == block.places.size && item != null -> depths[shared - 1] + 1
                    else -> depths[shared - 1] + 2
                },
            )
            while (depths.size > shared) depths.removeAt(depths.lastIndex)
            for (i in shared until block.places.size) {
                val place = block.places[i]
                check(place is QuoteLevel || item != null && i == block.places.lastIndex) { "a list that no item starts" }
                depths += open.size
                open += Open(if (place is ListLevel) NodeKind.of(place.kind) else NodeKind.QUOTE, place.number)
            }
            if (item != null) open += Open(open.last().kind.item, checked = item.checked)
            last = block.places
            val content = if (end > start) listOf(TreeNode.text(text.substring(start, end), marks.copyOfRange(start, end))) else emptyList()
            open.last().content += when (block) {
                is EditorBlock.Paragraph, is EditorBlock.Item -> TreeNode(NodeKind.PARAGRAPH, content, align = block.align)
                is EditorBlock.Heading -> TreeNode(NodeKind.HEADING, content, align = block.align, level = block.level)
                is EditorBlock.Code -> TreeNode(NodeKind.CODE, content)
                is EditorBlock.Rule -> TreeNode(NodeKind.RULE)
            }
            start = end + 1
        }
        closeTo(1)
        return TreeNode(NodeKind.DOC, open.single().content)
    }

    private fun blockOf(node: TreeNode): EditableBlock = when (node.kind) {
        NodeKind.PARAGRAPH -> EditableBlock.Paragraph(inline(node), node.align)
        NodeKind.HEADING -> EditableBlock.Heading(node.level!!, inline(node), node.align)
        NodeKind.CODE -> EditableBlock.Code(node.content.firstOrNull()?.text.orEmpty())
        NodeKind.RULE -> EditableBlock.Rule
        NodeKind.QUOTE -> EditableBlock.Quote(node.content.map(::blockOf))
        else -> EditableBlock.ItemList(
            node.kind.list,
            node.content.map { item ->
                val first = item.content[0]
                EditableListItem(inline(first), item.content.drop(1).map(::blockOf), item.checked, first.align)
            },
        )
    }

    private fun inline(node: TreeNode): List<EditableInline> = buildList {
        val run = node.content.firstOrNull() ?: return@buildList
        var i = 0
        while (i < run.text.length) {
            val mask = run.marks[i]
            val marks = MarkBits.marks(mask)
            val link = links.href(mask)
            if (run.text[i] == '\n') {
                add(EditableInline.HardBreak(marks, link))
                i++
                continue
            }
            val start = i
            while (i < run.text.length && run.text[i] != '\n' && run.marks[i] == mask) i++
            add(EditableInline.Text(run.text.substring(start, i), marks, link))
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
            fun textBlock(kind: NodeKind, content: List<EditableInline>, align: NoteTextAlign?, level: HeadingLevel? = null): TreeNode {
                val text = StringBuilder()
                val marks = mutableListOf<Int>()
                for (node in content) {
                    val bits = MarkBits.of(node.marks) or (node.link?.let(links::bits) ?: 0)
                    when (node) {
                        is EditableInline.Text -> {
                            text.append(node.text)
                            repeat(node.text.length) { marks += bits }
                        }
                        is EditableInline.HardBreak -> {
                            text.append('\n')
                            marks += bits or MarkBits.BREAK
                        }
                    }
                }
                val run = if (text.isEmpty()) emptyList() else listOf(TreeNode.text(text.toString(), marks.toIntArray()))
                return TreeNode(kind, run, align = align, level = level)
            }
            fun node(block: EditableBlock): TreeNode = when (block) {
                is EditableBlock.Paragraph -> textBlock(NodeKind.PARAGRAPH, block.content, block.align)
                is EditableBlock.Heading -> textBlock(NodeKind.HEADING, block.content, block.align, block.level)
                is EditableBlock.Quote -> TreeNode(NodeKind.QUOTE, block.blocks.map(::node))
                is EditableBlock.Code -> TreeNode(
                    NodeKind.CODE,
                    if (block.text.isEmpty()) emptyList()
                    else listOf(TreeNode.text(block.text, IntArray(block.text.length) { if (block.text[it] == '\n') MarkBits.BREAK else 0 })),
                )
                EditableBlock.Rule -> TreeNode(NodeKind.RULE)
                is EditableBlock.ItemList -> {
                    val list = NodeKind.of(block.kind)
                    TreeNode(list, block.items.map { item -> TreeNode(list.item, listOf(textBlock(NodeKind.PARAGRAPH, item.content, item.align)) + item.blocks.map(::node), checked = item.checked) })
                }
            }
            var last = 0
            return of(TreeNode(NodeKind.DOC, document.blocks.map(::node).ifEmpty { listOf(EMPTY_PARAGRAPH) }), links) { ++last }
        }

        /** The flat text of a tree. A quote or a list with no number, or one that came before, gets one from [newNumber]. */
        internal fun of(tree: TreeNode, links: LinkTable, newNumber: () -> Int): EditorText {
            val text = StringBuilder()
            val marks = mutableListOf<IntArray>()
            val blocks = mutableListOf<EditorBlock>()
            val used = mutableSetOf<Int>()
            fun number(node: TreeNode) = if (node.number != 0 && used.add(node.number)) node.number else newNumber().also(used::add)
            fun textBlock(node: TreeNode, block: EditorBlock) {
                if (blocks.isNotEmpty()) {
                    text.append('\n')
                    marks += intArrayOf(0)
                }
                blocks += block
                node.content.forEach {
                    text.append(it.text)
                    marks += it.marks
                }
            }
            fun walk(nodes: List<TreeNode>, places: List<Place>) {
                for (node in nodes) when (node.kind) {
                    NodeKind.PARAGRAPH -> textBlock(node, EditorBlock.Paragraph(places, node.align))
                    NodeKind.HEADING -> textBlock(node, EditorBlock.Heading(node.level!!, places, node.align))
                    NodeKind.CODE -> textBlock(node, EditorBlock.Code(places))
                    NodeKind.RULE -> textBlock(node, EditorBlock.Rule(places))
                    NodeKind.QUOTE -> walk(node.content, places + QuoteLevel(number(node)))
                    else -> {
                        val inside = places + ListLevel(node.kind.list, number(node))
                        for (item in node.content) {
                            textBlock(item.content[0], EditorBlock.Item(inside, item.checked, item.content[0].align))
                            walk(item.content.drop(1), inside)
                        }
                    }
                }
            }
            walk(tree.content, emptyList())
            val all = IntArray(text.length)
            var at = 0
            for (piece in marks) {
                piece.copyInto(all, at)
                at += piece.size
            }
            return EditorText(text.toString(), all, blocks, links)
        }
    }
}
