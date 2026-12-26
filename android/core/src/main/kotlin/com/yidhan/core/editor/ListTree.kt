package com.yidhan.core.editor

import com.yidhan.core.editor.EditorBlock.Item
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_LIST_DEPTH
import com.yidhan.core.notehtml.MAX_QUOTE_DEPTH

/**
 * The blocks of some paragraphs, and what a key or a command does to the lists and quotes in them, as
 * the web's Tiptap has it (`EditorLists.swift`, `EditorBlocks.swift`). It knows nothing of text: a paragraph is its place
 * in [blocks]. `EditorListCorpusTest` replays the web's own results.
 *
 * Every change but [repair] can leave paths that are not a tree. Run [repair] after it.
 */
internal class ListTree(blocks: List<EditorBlock>, private val newList: () -> Int) {
    val blocks = blocks.toMutableList()

    /** The lists the paragraph is in, or null when it is no item or not there. */
    fun path(at: Int): List<ListLevel>? = (blocks.getOrNull(at) as? Item)?.path

    /** The quotes the paragraph is in, or null when it is not there. */
    fun quotes(at: Int): List<Int>? = blocks.getOrNull(at)?.quotes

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
                blocks[item] = EditorBlock.Paragraph(blocks[item].quotes)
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
     *   that starts right after one of them is nested in it, whole. Other top items join. A rule stays.
     *   Paragraphs of one quote stay in it. Any others leave their quotes first, as `clearNodes` has it.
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
        // A rule between the items leaves two lists.
        val items = selected.filter { path(it) != null }
        if (items.isEmpty()) return false
        join(items.first())
        join(items.last())
        return true
    }

    private fun makeItems(list: ListLevel, selected: IntRange) {
        val quotes = blocks[selected.first].quotes
        val canWrap = selected.all { blocks[it].quotes == quotes && (blocks[it] is EditorBlock.Paragraph || blocks[it] is Item) }
        if (!canWrap) selected.forEach(::leaveQuotes)
        val item = Item(listOf(list))
        if (path(selected.first) != null) {
            for (at in selected) makeItem(at, item)
            return
        }
        val reached = subtreeEnd(topItem(selected.last))
        var at = selected.first
        while (at <= selected.last) {
            if (path(at) == null) {
                makeItem(at++, item)
                continue
            }
            val nests = path(at - 1) == item.path && quotes(at - 1) == quotes(at)
            val end = listEnd(at)
            for (i in at..if (nests) end else minOf(end, reached)) setPath(i, item.path + path(i)!!.drop(if (nests) 0 else 1))
            at = end + 1
        }
    }

    private fun makeItem(at: Int, item: Item) {
        if (blocks[at] !is EditorBlock.Rule) blocks[at] = item.inQuotes(blocks[at].quotes)
    }

    private fun changeKind(item: Int, kind: ListKind) {
        val own = path(item)!!
        val list = listStart(item)..listEnd(item)
        if (own.last().isTask == (kind == ListKind.TASK)) return rename(list, own.lastIndex, own.last(), own.last().copy(kind = kind))
        // The web builds every item anew, as the other item type.
        for (at in list) setPath(at, path(at)!!.mapIndexed { depth, level -> if (depth < own.lastIndex) level else level.copy(kind = kind) }).also { untick(at) }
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
        fun beside(at: Int) = path(at)?.takeIf { quotes(at) == quotes(item) && it.size >= own.size && it.take(depth) == own.take(depth) && it[depth].kind == own.last().kind }?.get(depth)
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
     * whose last nested list is of the same kind, it joins that one. A quote that comes back is a new
     * quote, too, and no list goes over the edge of one. A tree does not change.
     */
    fun repair() {
        var quotesWere = emptyList<Int>()
        var quotes = emptyList<Int>()
        val seenQuotes = mutableSetOf<Int>()
        var open = emptyList<ListLevel>()
        val seen = mutableSetOf<ListLevel>()
        val renamed = mutableMapOf<ListLevel, ListLevel>()
        for (at in blocks.indices) {
            val were = blocks[at].quotes
            val shared = were.shared(quotesWere)
            val now = if (were == quotesWere) quotes else quotes.take(shared) + were.drop(shared).map { if (it in seenQuotes) newList() else it }
            if (now != were) blocks[at] = blocks[at].inQuotes(now)
            if (now != quotes) {
                open = emptyList()
                seenQuotes += were
                seenQuotes += now
            }
            quotesWere = were
            quotes = now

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

    // Quotes. A level is a place in a paragraph's quotes, 0 for the outermost.

    /** The first and last paragraph of what holds [at] directly in its first [level] quotes: a quote, a whole list, or [at] itself. */
    private fun whole(at: Int, level: Int): IntRange {
        fun run(isIn: (Int) -> Boolean): IntRange {
            var first = at
            while (isIn(first - 1)) first--
            var last = at
            while (isIn(last + 1)) last++
            return first..last
        }
        val quotes = blocks[at].quotes
        if (quotes.size > level) return run { isInQuote(it, quotes.take(level + 1)) }
        val list = path(at)?.first() ?: return at..at
        return run { path(it)?.first() == list }
    }

    private fun isInQuote(at: Int, quote: List<Int>) = quotes(at)?.let { it.size >= quote.size && it.shared(quote) == quote.size } == true

    private inline fun changeQuotes(range: IntRange, change: (List<Int>) -> List<Int>) {
        for (at in range) blocks[at] = blocks[at].inQuotes(change(blocks[at].quotes))
    }

    /** The paragraph leaves the quote it is directly in. One in the middle splits the quote. */
    fun leaveQuote(at: Int) = changeQuotes(at..at) { it.dropLast(1) }

    /** Whether [at] starts, or ends, the quote it is directly in. */
    fun isAtQuoteEdge(at: Int): Boolean = blocks[at].quotes.let { !isInQuote(at - 1, it) || !isInQuote(at + 1, it) }

    /** The quote [at] is directly in ends before it, and another one starts there. */
    fun splitQuote(at: Int) {
        val quote = blocks[at].quotes
        val new = newList()
        changeQuotes(at..whole(at, quote.lastIndex).last) { it.take(quote.lastIndex) + new + it.drop(quote.size) }
    }

    /** The quote that starts at [at], at this level, goes on in the one right before it. */
    fun joinQuoteBefore(at: Int, level: Int) {
        val into = blocks[at - 1].quotes[level]
        changeQuotes(whole(at, level)) { it.toMutableList().also { quotes -> quotes[level] = into } }
    }

    /**
     * What starts at [at] moves to the end of the quote right before it, at this level: a paragraph, a
     * whole list, a rule. A quote right after it then joins that one too (ProseMirror's `deleteBarrier`).
     */
    fun moveIntoQuoteBefore(at: Int, level: Int) {
        val quote = blocks[at - 1].quotes.take(level + 1)
        val moved = whole(at, level)
        changeQuotes(moved) { quote }
        val next = moved.last + 1
        if (quotes(next)?.let { it.size > level && it.shared(quote) == level } == true) joinQuoteBefore(next, level)
    }

    /**
     * The paragraphs out of their quotes, and each as [block] out of its lists, or as it is when it has others
     * nested in it ([take]). False when nothing changes.
     */
    fun free(selected: IntRange, block: EditorBlock): Boolean {
        val before = blocks.toList()
        // The last one first: an item whose nested ones are gone can go too.
        for (at in selected.reversed()) {
            leaveQuotes(at)
            if (path(at) != null) take(at, block)
        }
        return blocks != before
    }

    /** The paragraph out of every quote, on its way to [take]. What else is in its list, or deeper in quotes with it, goes out as far as that is (Tiptap's `clearNodes`). */
    fun leaveQuotes(at: Int) {
        while (blocks[at].quotes.size > 1) changeQuotes(whole(at, 1)) { it.drop(1) }
        if (blocks[at].quotes.isNotEmpty()) changeQuotes(whole(at, 1)) { emptyList() }
    }

    /**
     * The Quote button (Tiptap's `toggleBlockquote`). False when nothing changes.
     *
     * - With every selected paragraph in a quote, they leave the innermost one they share. In a list in
     *   it, an item with none nested in it leaves its list instead: `lift` takes out the innermost thing there is.
     * - Otherwise they go into a new quote, whole lists and whole quotes, inside the quotes they all share.
     *   Inside one list nothing changes: an item does not start with a quote.
     */
    fun toggleQuote(selected: IntRange): Boolean {
        val first = blocks[selected.first].quotes
        val level = selected.minOf { blocks[it].quotes.shared(first) }
        val list = path(selected.first)?.first()
        val isInOneList = list != null && selected.all { path(it)?.first() == list }
        if (selected.all { blocks[it].quotes.isNotEmpty() }) {
            if (isInOneList) {
                if (selected.first != selected.last || path(selected.first)!!.size > 1 || subtreeEnd(selected.first) > selected.first) return false
                lift(selected.toList())
                return true
            }
            if (level == 0) return false
            changeQuotes(whole(selected.first, level).first..whole(selected.last, level).last) { it.take(level - 1) + it.drop(level) }
            return true
        }
        val range = whole(selected.first, level).first..whole(selected.last, level).last
        if (isInOneList || range.any { blocks[it].quotes.size >= MAX_QUOTE_DEPTH }) return false
        val quote = newList()
        changeQuotes(range) { it.take(level) + quote + it.drop(level) }
        return true
    }

    /** `> `: the paragraph goes into a new quote, or into the one right before it (Tiptap's `wrappingInputRule`). */
    fun quote(at: Int): Boolean {
        val own = blocks[at].quotes
        if (own.size >= MAX_QUOTE_DEPTH) return false
        val before = quotes(at - 1)?.takeIf { it.size > own.size && it.shared(own) == own.size }
        changeQuotes(at..at) { own + (before?.get(own.size) ?: newList()) }
        return true
    }

    /** The same for quotes as [continueLists]: what follows a paragraph that was in the quotes [old] goes on in those of the one it joined. */
    fun continueQuotes(from: Int, old: List<Int>, new: List<Int>) {
        var at = from
        while (true) {
            val quotes = quotes(at)?.takeIf { old.isNotEmpty() && it.firstOrNull() == old[0] } ?: return
            val shared = quotes.shared(old).coerceAtMost(new.size)
            changeQuotes(at..at) { new.take(shared) + it.drop(shared) }
            at++
        }
    }

    /** Whether the paragraphs from [range]'s first to its last are all of a list or a quote. */
    fun isWhole(range: IntRange): Boolean {
        val level = blocks[range.first].quotes.shared(blocks[range.last].quotes)
        return (level downTo 1).any { whole(range.first, it - 1) == range }
    }

    /** Whether what holds [at] at this level starts, or ends, there. */
    fun startsWhole(at: Int, level: Int) = whole(at, level).first == at
    fun endsWhole(at: Int, level: Int) = whole(at, level).last == at
}
