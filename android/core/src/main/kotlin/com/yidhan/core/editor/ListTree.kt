package com.yidhan.core.editor

import com.yidhan.core.editor.EditorBlock.Item
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_LIST_DEPTH

/**
 * The blocks of some paragraphs, and what a key or a command does to the lists in them, as the
 * web's Tiptap has it (`EditorLists.swift`). It knows nothing of text: a paragraph is its place
 * in [blocks]. `EditorListCorpusTest` replays the web's own results.
 *
 * Every change but [repair] can leave paths that are not a tree. Run [repair] after it.
 */
internal class ListTree(blocks: List<EditorBlock>, private val newList: () -> Int) {
    val blocks = blocks.toMutableList()

    /** The lists the paragraph is in, or null when it is no item or not there. */
    fun path(at: Int): List<ListLevel>? = (blocks.getOrNull(at) as? Item)?.path

    private fun setPath(at: Int, path: List<ListLevel>) {
        blocks[at] = (blocks[at] as Item).movedTo(path)
    }

    // Where things are

    /** The last paragraph nested in the item, or the item itself. */
    fun subtreeEnd(item: Int): Int {
        val own = path(item) ?: return item
        var end = item
        while (path(end + 1)?.let { it.size > own.size && it.isIn(own) } == true) end++
        return end
    }

    /** The first item of the item's list. A paragraph that is no item is all there is of itself. */
    fun listStart(item: Int): Int {
        val own = path(item) ?: return item
        var start = item
        while (path(start - 1)?.isIn(own) == true) start--
        return start
    }

    /** The last paragraph of the item's list, with what is nested in it. */
    fun listEnd(item: Int): Int {
        val own = path(item) ?: return item
        var end = item
        while (path(end + 1)?.isIn(own) == true) end++
        return end
    }

    fun untick(item: Int) {
        (blocks[item] as? Item)?.let { blocks[item] = it.unchecked }
    }

    private fun topItem(item: Int): Int {
        var at = item
        while ((path(at)?.size ?: 1) > 1) at--
        return at
    }

    /**
     * The items a command acts on, as ProseMirror's `blockRange` finds them: those of the innermost
     * list that holds all of [selected]. Null when it holds a paragraph or two top lists.
     *
     * [tasks] looks only at checklists (true) or only at the other lists (false): a key acts on the
     * innermost list of one item type, whatever is in between.
     */
    private fun commonItems(selected: IntRange, tasks: Boolean? = null): List<Int>? {
        val first = path(selected.first) ?: return null
        var depth = selected.minOf { i -> path(i)?.zip(first)?.takeWhile { (a, b) -> a == b }?.size ?: 0 }
        while (tasks != null && depth > 0 && first[depth - 1].isTask != tasks) depth--
        if (depth == 0) return null
        val list = first.take(depth)
        var start = selected.first
        while (path(start) != list) start--
        return (start..selected.last).filter { path(it) == list }
    }

    // Commands

    /**
     * The Shift+Tab items: the common ones, or over several top lists every item. Empty when there is
     * none. A checklist goes first, as on the web: from a bullet nested in a task, the task is lifted.
     */
    fun itemsToLift(selected: IntRange): List<Int> =
        commonItems(selected, tasks = true) ?: commonItems(selected, tasks = false) ?: selected.filter { path(it) != null }

    /**
     * Items go one level out, with what is nested in them: a top item becomes a paragraph, a nested
     * one an item of the list around its own. The items after the last one, in its list, become
     * nested in it. They join its last nested list when that is of the same kind.
     *
     * Out of a checklist into a bullet or a number, or the other way, the web leaves a second paragraph
     * in the item around. An item holds one paragraph here, so it becomes the next item instead (K8-5).
     */
    fun lift(items: List<Int>) {
        for (item in items) {
            val own = path(item) ?: continue
            if (own.size == 1) {
                blocks[item] = EditorBlock.Paragraph
                continue
            }
            val end = subtreeEnd(item)
            if (item == items.last() && end > item && path(end + 1) == own) {
                val nested = path(end)!![own.size]
                if (nested.kind == own.last().kind) rename(end + 1..listEnd(end + 1), own.lastIndex, own.last(), nested)
            }
            setPath(item, own.dropLast(1))
        }
    }

    /**
     * Tab: items go one level in, with what is nested in them. They join the last list nested in the
     * item before them when it is of their kind, or start one. False when nothing changes: the first
     * of them starts its list, or the selection is not all in one list. The checklist the selection
     * is in goes first, then the other list.
     */
    fun sink(selected: IntRange): Boolean = sink(selected, tasks = true) || sink(selected, tasks = false)

    private fun sink(selected: IntRange, tasks: Boolean): Boolean {
        val items = commonItems(selected, tasks) ?: return false
        val first = items.first()
        val own = path(first)!!
        val before = path(first - 1)?.takeIf { it.isIn(own) } ?: return false
        val moved = first..subtreeEnd(items.last())
        if (moved.any { path(it)!!.size >= MAX_LIST_DEPTH }) return false
        val into = before.getOrNull(own.size)?.takeIf { it.kind == own.last().kind } ?: ListLevel(own.last().kind, newList())
        for (at in moved) path(at)!!.let { setPath(at, own + into + it.drop(own.size)) }
        return true
    }

    /**
     * The bullet, number and checklist buttons (Tiptap's `toggleList`). False when nothing changes.
     *
     * - Over items that share a list, it acts on the list the selection starts in. When that is of
     *   this kind already, the items of the innermost shared list of this item type go one level out,
     *   and with no such list nothing changes. Otherwise it changes kind, whole. The lists nested in
     *   it do not, except to or from a checklist: then they all change, and no item is ticked.
     * - Over items of several top lists: all of this kind go one level out. Otherwise those lists
     *   change kind.
     * - From an item into other blocks: each becomes an item of one new list, none nested.
     * - From another block on: each paragraph and heading becomes an item of one new list. A list
     *   that starts right after one of them is nested in it, whole. Other top items join.
     *
     * Then the lists of its kind right before and after the result join it.
     */
    fun toggle(kind: ListKind, selected: IntRange): Boolean {
        val paths = selected.map(::path)
        when {
            null in paths -> makeItems(ListLevel(kind, newList()), selected)
            commonItems(selected) != null -> {
                if (paths[0]!!.last().kind == kind) {
                    lift(commonItems(selected, tasks = kind == ListKind.TASK) ?: return false)
                    return true
                }
                changeKind(selected.first, kind)
            }
            paths.all { it!!.last().kind == kind } -> {
                lift(selected.toList())
                return true
            }
            else -> {
                var at = topItem(selected.first)
                while (at <= selected.last) {
                    changeKind(at, kind)
                    join(at)
                    at = listEnd(at) + 1
                }
                return true
            }
        }
        join(selected.first)
        return true
    }

    private fun makeItems(list: ListLevel, selected: IntRange) {
        val item = Item(listOf(list))
        if (path(selected.first) != null) {
            for (at in selected) blocks[at] = item
            return
        }
        val reached = subtreeEnd(topItem(selected.last))
        var at = selected.first
        while (at <= selected.last) {
            if (path(at) == null) {
                blocks[at++] = item
                continue
            }
            val nests = path(at - 1) == item.path
            val end = listEnd(at)
            for (i in at..if (nests) end else minOf(end, reached)) setPath(i, item.path + path(i)!!.drop(if (nests) 0 else 1))
            at = end + 1
        }
    }

    private fun changeKind(item: Int, kind: ListKind) {
        val own = path(item)!!
        val list = listStart(item)..listEnd(item)
        if (own.last().isTask == (kind == ListKind.TASK)) return rename(list, own.lastIndex, own.last(), own.last().copy(kind = kind))
        // The web builds every item anew, as the other item type.
        for (at in list) blocks[at] = Item(path(at)!!.mapIndexed { depth, level -> if (depth < own.lastIndex) level else level.copy(kind = kind) })
    }

    /** Puts [to] in place of the list [from] at one depth of the paths in [range]. */
    private fun rename(range: IntRange, depth: Int, from: ListLevel, to: ListLevel) {
        for (at in range) {
            val path = path(at) ?: continue
            if (path.getOrNull(depth) == from) setPath(at, path.toMutableList().also { it[depth] = to })
        }
    }

    /** The item's list and those of its kind right before and after it, in the same place, become one (Tiptap's `joinListBackwards` and `joinListForwards`). */
    fun join(item: Int) {
        val own = path(item)!!
        val depth = own.lastIndex
        fun beside(at: Int) = path(at)?.takeIf { it.size >= own.size && it.take(depth) == own.take(depth) && it[depth].kind == own.last().kind }?.get(depth)
        val list = listStart(item)..listEnd(item)
        beside(list.last + 1)?.let { rename(list.last + 1..blocks.lastIndex, depth, it, own.last()) }
        beside(list.first - 1)?.let { rename(list.first..blocks.lastIndex, depth, own.last(), it) }
    }

    /**
     * One item as a paragraph or heading, out of every list (Tiptap's `setNode`). An item with others
     * nested in it stays an item: at the top nothing changes, and a nested one goes to the top with
     * what it holds. False when nothing changes.
     */
    fun take(item: Int, block: EditorBlock): Boolean {
        val own = path(item)!!
        val end = subtreeEnd(item)
        when {
            end == item -> blocks[item] = block
            own.size == 1 -> return false
            else -> for (at in item..end) setPath(at, path(at)!!.drop(own.lastIndex))
        }
        return true
    }

    /**
     * After an item with the path [old] was joined into one with the path [new], or replaced by it:
     * what follows it in its lists follows on in the new one's, as ProseMirror joins the two. A
     * checklist and another list hold different item types, so those two never join.
     */
    fun continueLists(from: Int, old: List<ListLevel>, new: List<ListLevel>) {
        var at = from
        val joins = old.zip(new).takeWhile { (a, b) -> a.isTask == b.isTask }.size
        while (true) {
            val path = path(at)?.takeIf { it[0] == old[0] } ?: return
            val shared = path.zip(old).takeWhile { (a, b) -> a == b }.size.coerceAtMost(joins)
            setPath(at++, new.take(shared) + path.drop(shared))
        }
    }

    /**
     * Makes the paths a tree again. Each item keeps the lists that are open and its own. A list in
     * between that is no longer open has lost the item it hung from, so it goes, and what was in it
     * moves out a level. A list that comes back after it was closed is a new list. Right after an item
     * whose last nested list is of the same kind, it joins that one. A tree does not change.
     */
    fun repair() {
        var open = emptyList<ListLevel>()
        val seen = mutableSetOf<ListLevel>()
        val renamed = mutableMapOf<ListLevel, ListLevel>()
        for (at in blocks.indices) {
            val path = path(at)
            if (path == null) {
                open = emptyList()
                continue
            }
            val levels = mutableListOf<ListLevel>()
            path.forEachIndexed { depth, original ->
                val level = renamed[original] ?: original
                val here = open.getOrNull(levels.size)
                when {
                    level == here -> levels += level
                    depth < path.lastIndex -> Unit
                    level !in seen -> levels += level
                    else -> {
                        val list = here?.takeIf { levels.isNotEmpty() && it.kind == level.kind } ?: level.copy(list = newList())
                        renamed[original] = list
                        levels += list
                    }
                }
            }
            // Pasted into a deep item, a list can reach too far down. It stays at the last level there is.
            open = levels.take(MAX_LIST_DEPTH)
            if (open != path) setPath(at, open)
            seen += open
        }
    }
}
