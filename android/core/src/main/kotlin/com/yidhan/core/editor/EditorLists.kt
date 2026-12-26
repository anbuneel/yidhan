package com.yidhan.core.editor

import com.yidhan.core.editor.EditorBlock.Item

/**
 * The lists and quotes of the live text: it hands [ListTree] the paragraphs around a change, and writes back
 * what came out. Paragraphs are named by where they start.
 */
internal class EditorLists(private val buffer: EditorBuffer, private val history: EditorHistory) {
    /** The highest number a list or a quote has had since the note opened. Undo can bring an old one back, so none is used twice. */
    private var last = 0

    fun load(blocks: List<EditorBlock>) {
        last = blocks.maxOf(EditorBlock::highestNumber)
    }

    fun newList(): Int = ++last

    /**
     * The paragraphs from [from] to [to], and the items and quoted paragraphs that touch them on either
     * side: all that a change there can reach. [first] and [last] are the places of the two in the tree.
     */
    inner class Around(from: Int, to: Int) {
        val starts: List<Int>
        val first: Int
        val last: Int
        val tree: ListTree

        init {
            val before = generateSequence(buffer.previousParagraph(from), buffer::previousParagraph).takeWhile(::isNested).toList().asReversed()
            val inside = generateSequence(from, buffer::nextParagraph).takeWhile { it <= to }.toList()
            val after = generateSequence(buffer.nextParagraph(inside.last()), buffer::nextParagraph).takeWhile(::isNested)
            starts = before + inside + after
            first = before.size
            last = first + inside.lastIndex
            tree = ListTree(starts.map(buffer::block), ::newList)
        }

        private fun isNested(start: Int) = buffer.block(start).let { it is Item || it.quotes.isNotEmpty() }
    }

    /** Whether [change] would change anything from the first to the last of [paragraphs]. */
    fun canChange(paragraphs: List<Int>, change: ListTree.(IntRange) -> Boolean): Boolean =
        Around(paragraphs.first(), paragraphs.last()).run { tree.change(first..last) }

    /** Runs [change] on the paragraphs from [from] to [to], as part of the undo step in progress: [EditorHistory.begin] comes first. */
    fun <T> change(from: Int, to: Int = from, change: ListTree.(IntRange) -> T): T {
        val around = Around(from, to)
        val before = around.tree.blocks.toList()
        val result = around.tree.change(around.first..around.last)
        around.tree.repair()
        val after = around.tree.blocks
        val changed = after.indices.filter { after[it] != before[it] }
        if (changed.isNotEmpty()) history.cover(around.starts[changed.first()], around.starts[changed.last()])
        for (i in changed) buffer.setBlock(around.starts[i], buffer.paragraphEnd(around.starts[i]), after[i])
        return result
    }
}

/** The highest number of the lists and quotes it is in, or 0. */
internal fun EditorBlock.highestNumber(): Int = maxOf((this as? Item)?.path?.maxOf(ListLevel::list) ?: 0, quotes.maxOrNull() ?: 0)
