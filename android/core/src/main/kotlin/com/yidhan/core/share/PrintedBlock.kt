package com.yidhan.core.share

import com.yidhan.core.notehtml.Blockquote
import com.yidhan.core.notehtml.BulletList
import com.yidhan.core.notehtml.CodeBlock
import com.yidhan.core.notehtml.Container
import com.yidhan.core.notehtml.Heading
import com.yidhan.core.notehtml.HorizontalRule
import com.yidhan.core.notehtml.InlineRun
import com.yidhan.core.notehtml.LooseInline
import com.yidhan.core.notehtml.NoteBlock
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.notehtml.NoteTextAlign
import com.yidhan.core.notehtml.OrderedList
import com.yidhan.core.notehtml.Paragraph
import com.yidhan.core.notehtml.TaskList

/**
 * One block of a note as it is printed (`PrintedNote.swift`): the note's tree flattened to
 * blocks in reading order, with what the tree meant kept on each.
 */
data class PrintedBlock(
    val kind: Kind,
    val runs: List<InlineRun> = emptyList(),
    /** On the first block of a list item only. */
    val marker: Marker? = null,
    /** How many lists this block is inside. */
    val listDepth: Int = 0,
    /** How many quotes this block is inside. */
    val quoteDepth: Int = 0,
    /** Inside a checked task: all of it is struck through, as on the web. */
    val isStruck: Boolean = false,
    val align: NoteTextAlign? = null,
) {
    sealed interface Kind {
        data object Paragraph : Kind

        /** 1 to 3. Levels 4 to 6 are paragraphs, as the web editor loads them. */
        data class Heading(val level: Int) : Kind

        /** Text as stored, newlines included, in one run. */
        data object Code : Kind
        data object Rule : Kind
    }

    /** What stands before a list item's first block. */
    sealed interface Marker {
        data object Bullet : Marker

        /** Counted from 1 in each list: stored HTML has no `start`. */
        data class Number(val number: Int) : Marker
        data class Checkbox(val isChecked: Boolean) : Marker
    }

    val text: String get() = runs.joinToString("") { it.text }

    /** Never prints the note. */
    override fun toString() = "PrintedBlock($kind)"

    companion object {
        /** The note's blocks. No text is left out: an unknown tag keeps its children. */
        fun of(document: NoteDocument): List<PrintedBlock> = blocks(document.blocks, PrintedBlock(Kind.Paragraph))

        /** [around] holds the depths and the strike of the place the blocks are in. */
        private fun blocks(blocks: List<NoteBlock>, around: PrintedBlock): List<PrintedBlock> = blocks.flatMap { block ->
            when (block) {
                is Paragraph -> listOf(around.copy(runs = InlineRun.runs(block.content), align = block.textAlign))
                is LooseInline -> listOf(around.copy(runs = InlineRun.runs(block.content)))
                is Heading -> {
                    val runs = InlineRun.runs(block.content)
                    // The reader does not align levels 4 to 6 either.
                    listOf(if (block.level <= 3) around.copy(kind = Kind.Heading(block.level), runs = runs, align = block.textAlign) else around.copy(runs = runs))
                }
                is CodeBlock -> listOf(around.copy(kind = Kind.Code, runs = listOf(InlineRun(block.text)).filter { it.text.isNotEmpty() }))
                is HorizontalRule -> listOf(around.copy(kind = Kind.Rule))
                is Blockquote -> blocks(block.blocks, around.copy(quoteDepth = around.quoteDepth + 1))
                is Container -> blocks(block.blocks, around)
                is BulletList -> block.items.flatMap { item(it.blocks, Marker.Bullet, around) }
                is OrderedList -> block.items.flatMapIndexed { index, item -> item(item.blocks, Marker.Number(index + 1), around) }
                is TaskList -> block.items.flatMap {
                    item(it.blocks, Marker.Checkbox(it.isChecked), around.copy(isStruck = around.isStruck || it.isChecked))
                }
            }
        }

        private fun item(blocks: List<NoteBlock>, marker: Marker, around: PrintedBlock): List<PrintedBlock> {
            val inside = around.copy(listDepth = around.listDepth + 1)
            val item = blocks(blocks, inside)
            // An empty item, or one that opens with a list, keeps its marker on a line of its own.
            return if (item.isEmpty() || item[0].marker != null) listOf(inside.copy(marker = marker)) + item
            else listOf(item[0].copy(marker = marker)) + item.drop(1)
        }
    }
}
