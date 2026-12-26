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
// - `\n` ends a paragraph. Each paragraph, heading or list item of the model is one paragraph
//   of the string, and the last one has no `\n` after it.
// - A hard break (`<br>`) is a `\n` too, with [MarkBits.BREAK] on it. Android breaks a line
//   only at `\n`, not at U+2028, which the iPhone uses (K4-1, RESULTS.md).
// - Every character has a mask of marks. A `\n` that ends a paragraph has none.

/** What one paragraph of the text is. */
sealed interface EditorBlock {
    data object Paragraph : EditorBlock
    data class Heading(val level: HeadingLevel) : EditorBlock

    /**
     * A list item. [path] is the lists it is in, outermost first and its own last. Items with the
     * same path are items of one list. An item whose path is one level longer than the item before
     * it starts a list nested in that item. [ListTree] keeps the paths a tree.
     *
     * Two items of one checklist can differ in [checked], so ask whether they share a list by [path].
     */
    data class Item(val path: List<ListLevel>, val checked: Boolean = false) : EditorBlock {
        init {
            require(!checked || kind == ListKind.TASK) { "only a checklist's item has a tick" }
        }

        val kind: ListKind get() = path.last().kind
        val unchecked: Item get() = if (checked) Item(path) else this

        /** The item in another list. It keeps its tick only in a checklist, so a tick never comes back later. */
        fun movedTo(path: List<ListLevel>) = Item(path, checked && path.last().kind == ListKind.TASK)
    }
}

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

/** A character's marks as bits: one for each [EditableMark], and one for a hard break. */
object MarkBits {
    const val BREAK = 1 shl 30

    fun of(mark: EditableMark): Int = 1 shl mark.ordinal
    fun of(marks: Set<EditableMark>): Int = marks.fold(0) { bits, mark -> bits or of(mark) }
    fun marks(bits: Int): Set<EditableMark> = EditableMark.entries.filterTo(mutableSetOf()) { bits and of(it) != 0 }
}

/** Text with a mask for each character and a block for each paragraph: a whole note, or a few paragraphs of one. */
class EditorText(val text: String, val marks: IntArray, val blocks: List<EditorBlock>) {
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
        for (block in blocks) {
            var end = start
            while (end < text.length && !endsParagraph(end)) end++
            val content = inline(start, end)
            start = end + 1
            if (block !is EditorBlock.Item) open.clear()
            when (block) {
                EditorBlock.Paragraph -> out += EditableBlock.Paragraph(content)
                is EditorBlock.Heading -> out += EditableBlock.Heading(block.level, content)
                is EditorBlock.Item -> {
                    val shared = open.zip(block.path).takeWhile { (list, level) -> list.level == level }.size
                    while (open.size > shared) open.removeAt(open.lastIndex)
                    if (block.path.size > shared) {
                        check(block.path.size == shared + 1) { "an item with no item around it" }
                        val list = OpenList(block.path.last())
                        val model = EditableBlock.ItemList(list.level.kind, list.items)
                        if (open.isEmpty()) out += model else open.last().nested += model
                        open += list
                    }
                    open.last().add(content, block.checked)
                }
            }
        }
        return EditableDocument(out)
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
            if (text[i] == '\n') {
                add(EditableInline.HardBreak(marks))
                i++
                continue
            }
            val start = i
            while (i < to && text[i] != '\n' && this@EditorText.marks[i] == this@EditorText.marks[start]) i++
            add(EditableInline.Text(text.substring(start, i), marks))
        }
    }

    override fun equals(other: Any?) =
        other is EditorText && text == other.text && marks.contentEquals(other.marks) && blocks == other.blocks

    override fun hashCode() = text.hashCode()

    companion object {
        /** The text of a note [openNote] opened. One with no blocks is one empty paragraph here. */
        fun of(document: EditableDocument): EditorText {
            val text = StringBuilder()
            val marks = mutableListOf<Int>()
            fun add(piece: String, mask: Int) {
                text.append(piece)
                repeat(piece.length) { marks += mask }
            }
            fun addAll(content: List<EditableInline>) {
                for (node in content) when (node) {
                    is EditableInline.Text -> add(node.text, MarkBits.of(node.marks))
                    is EditableInline.HardBreak -> add("\n", MarkBits.of(node.marks) or MarkBits.BREAK)
                }
            }
            val blocks = mutableListOf<EditorBlock>()
            fun paragraph(block: EditorBlock, content: List<EditableInline>) {
                if (blocks.isNotEmpty()) add("\n", 0)
                blocks += block
                addAll(content)
            }
            var lists = 0
            fun list(list: EditableBlock.ItemList, around: List<ListLevel>) {
                val path = around + ListLevel(list.kind, ++lists)
                for (item in list.items) {
                    paragraph(EditorBlock.Item(path, item.checked), item.content)
                    item.lists.forEach { list(it, path) }
                }
            }
            for (block in document.blocks) {
                when (block) {
                    is EditableBlock.Paragraph -> paragraph(EditorBlock.Paragraph, block.content)
                    is EditableBlock.Heading -> paragraph(EditorBlock.Heading(block.level), block.content)
                    is EditableBlock.ItemList -> list(block, emptyList())
                }
            }
            return EditorText(text.toString(), marks.toIntArray(), blocks.ifEmpty { listOf(EditorBlock.Paragraph) })
        }
    }
}
