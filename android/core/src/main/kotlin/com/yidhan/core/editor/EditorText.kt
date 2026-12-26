package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableBlock
import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableInline
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel

// A note as the text view holds it: one string.
//
// - `\n` ends a paragraph. Each paragraph or heading of the model is one paragraph of the
//   string, and the last one has no `\n` after it.
// - A hard break (`<br>`) is a `\n` too, with [MarkBits.BREAK] on it. Android breaks a line
//   only at `\n`, not at U+2028, which the iPhone uses (K4-1, RESULTS.md).
// - Every character has a mask of marks. A `\n` that ends a paragraph has none.

/** What one paragraph of the text is. */
sealed interface EditorBlock {
    data object Paragraph : EditorBlock
    data class Heading(val level: HeadingLevel) : EditorBlock
}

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
        return EditableDocument(
            blocks.map { block ->
                var end = start
                while (end < text.length && !endsParagraph(end)) end++
                val content = inline(start, end)
                start = end + 1
                when (block) {
                    EditorBlock.Paragraph -> EditableBlock.Paragraph(content)
                    is EditorBlock.Heading -> EditableBlock.Heading(block.level, content)
                }
            },
        )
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
            val blocks = document.blocks.mapIndexed { index, block ->
                if (index > 0) add("\n", 0)
                when (block) {
                    is EditableBlock.Paragraph -> EditorBlock.Paragraph.also { addAll(block.content) }
                    is EditableBlock.Heading -> EditorBlock.Heading(block.level).also { addAll(block.content) }
                    is EditableBlock.ItemList -> error("The editor has no lists until K4-4; openNote refuses them")
                }
            }
            return EditorText(text.toString(), marks.toIntArray(), blocks.ifEmpty { listOf(EditorBlock.Paragraph) })
        }
    }
}
