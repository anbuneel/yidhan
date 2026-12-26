package com.yidhan.core.editor

import com.yidhan.core.editor.EditorBlock.Item
import com.yidhan.core.notehtml.ListKind

/**
 * Flat lists: the list part of the rules, as the web's Tiptap has it (`EditorLists.swift`).
 * `EditorListCorpusTest` replays the web's own results.
 *
 * Every method writes to the undo step in progress, so [EditorHistory.begin] comes first.
 * Paragraphs are named by where they start.
 */
internal class EditorLists(private val buffer: EditorBuffer, private val history: EditorHistory) {
    /** The highest list number used since the note opened. Undo can bring an old one back, so none is used twice. */
    private var last = 0

    fun load(blocks: Int) {
        last = blocks
    }

    fun newList(): Int = ++last

    /** Makes one paragraph this block. */
    fun set(start: Int, block: EditorBlock) {
        if (buffer.block(start) == block) return
        history.cover(start, start)
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
    }

    /** Whether the item at [start] is the first of its list. */
    fun startsList(start: Int): Boolean = buffer.previousParagraph(start)?.let(buffer::block) != buffer.block(start)

    /** Whether the item at [start] is the last of its list. */
    fun endsList(start: Int): Boolean = buffer.nextParagraph(start)?.let(buffer::block) != buffer.block(start)

    /** Turns the items from [start] on that are [from] into [to]. */
    fun changeRun(start: Int?, from: EditorBlock, to: Item) {
        var at = start
        while (at != null && buffer.block(at) == from) {
            set(at, to)
            at = buffer.nextParagraph(at)
        }
    }

    /** Items leave their list as [block], and the list splits around them. */
    fun lift(items: List<Int>, block: EditorBlock = EditorBlock.Paragraph) {
        for (item in items) set(item, block)
        for (item in items) separate(buffer.nextParagraph(item))
    }

    /**
     * Makes the items from [start] on a list of their own when the start of their list is cut off
     * from them. Without a number of its own, the second half would join the first again when
     * what is between them is deleted. The web keeps them two lists.
     */
    fun separate(start: Int?) {
        val item = start?.let(buffer::block) as? Item ?: return
        if (!startsList(start)) return
        var before = buffer.previousParagraph(start)
        while (before != null) {
            if (buffer.block(before) == item) return changeRun(start, item, item.copy(list = newList()))
            before = buffer.previousParagraph(before)
        }
    }

    /** Joins lists of one kind that touch, from the list before the one at [first] to the one after the one at [last]. */
    fun merge(first: Int, last: Int) {
        val end = listEnd(last)
        val start = listStart(first)
        var at = buffer.previousParagraph(start) ?: start
        while (at <= end) {
            val next = buffer.nextParagraph(at) ?: return
            val item = buffer.block(at)
            val after = buffer.block(next)
            if (item is Item && after is Item && item != after && item.kind == after.kind) changeRun(next, after, item)
            at = next
        }
    }

    /**
     * The bullet and number buttons, over whole paragraphs (Tiptap's `toggleList`).
     *
     * - Items that are all of this kind leave their lists.
     * - Items of the other kind, in one list or several: those lists change kind, whole.
     * - Anything else: each paragraph, heading or item becomes an item of one new list.
     *
     * Then lists of this kind that touch the result join it.
     */
    fun toggle(kind: ListKind, paragraphs: List<Int>) {
        val items = paragraphs.map(buffer::block).filterIsInstance<Item>()
        when {
            items.size < paragraphs.size -> {
                val item = Item(kind, newList())
                for (paragraph in paragraphs) set(paragraph, item)
            }
            items.all { it.kind == kind } -> return lift(paragraphs)
            else -> {
                var at: Int? = listStart(paragraphs.first())
                val end = listEnd(paragraphs.last())
                while (at != null && at <= end) {
                    set(at, (buffer.block(at) as Item).copy(kind = kind))
                    at = buffer.nextParagraph(at)
                }
            }
        }
        merge(paragraphs.first(), paragraphs.last())
    }

    private fun listStart(start: Int): Int {
        if (buffer.block(start) !is Item) return start
        var at = start
        while (!startsList(at)) at = buffer.previousParagraph(at)!!
        return at
    }

    private fun listEnd(start: Int): Int {
        if (buffer.block(start) !is Item) return start
        var at = start
        while (!endsList(at)) at = buffer.nextParagraph(at)!!
        return at
    }
}
