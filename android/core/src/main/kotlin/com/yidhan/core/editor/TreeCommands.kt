package com.yidhan.core.editor

import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteTextAlign

// What a key or a button does to a tree, as the web's editor has it. Each function is the command of
// Tiptap or ProseMirror it names, with its steps in the same order, so the two can be read side by side.
// A command returns whether it did anything. One that did not leaves the tree as it was.

private fun TreeEdit.findParent(accepts: (TreeNode) -> Boolean): Int? = from.let { place -> (place.depth downTo 1).firstOrNull { accepts(place.node(it)) } }

/**
 * `isActive`: with a caret, whether it is in such a node. Over a selection such nodes must cover all of it,
 * the places between the blocks too, so two centred items of a list are not centred together.
 */
internal fun TreeEdit.isActive(accepts: (TreeNode) -> Boolean): Boolean {
    var covered = 0
    var isIn = false
    doc.between(selection.from, selection.to) { node, pos, _, _ ->
        if (node.kind != NodeKind.TEXT && accepts(node)) {
            isIn = true
            covered += minOf(selection.to, pos + node.width) - maxOf(selection.from, pos)
        }
        true
    }
    return if (selection.isCaret) isIn else covered >= selection.to - selection.from
}

private fun TreeEdit.caret(): TreePos? = from.takeIf { selection.isCaret && it.parent.kind.isTextblock }

// Lists

/** Shift+Tab: the items leave their list, one level. A checklist's goes first. */
internal fun TreeEdit.liftItems() = liftItems(NodeKind.TASK_ITEM) || liftItems(NodeKind.ITEM)

/** `liftListItem`. */
internal fun TreeEdit.liftItems(item: NodeKind): Boolean = attempt {
    val range = from.rangeTo(to) { it.content.firstOrNull()?.kind == item } ?: return@attempt false
    if (from.node(range.depth - 1).kind == item) liftToOuterList(range, item) else liftOutOfList(range)
}

private fun TreeEdit.liftToOuterList(items: TreeRange, item: NodeKind): Boolean {
    var range = items
    val end = range.end
    val since = count
    val endOfList = range.to.end(range.depth)
    if (end < endOfList) {
        // The items after them go into the last one.
        val inner = TreeNode(item, listOf(range.parent.with(emptyList())))
        step(TreeStep.Around(end - 1, endOfList, end, endOfList, TreeSlice(listOf(inner), 1, 0), 1))
        range = TreeRange(at(range.from.pos), at(endOfList), range.depth)
    }
    lift(range, liftTarget(range) ?: return false)
    val after = at(map(end, since, -1) - 1)
    if (canJoin(after.pos) && after.nodeBefore!!.kind == after.nodeAfter!!.kind) join(after.pos)
    return true
}

private fun TreeEdit.liftOutOfList(range: TreeRange): Boolean {
    val list = range.parent
    val since = count
    // The items become one first.
    var pos = range.end
    for (i in range.endIndex - 1 downTo range.startIndex + 1) {
        pos -= list.content[i].width
        delete(pos - 1, pos + 1)
    }
    val start = at(range.start)
    val item = start.nodeAfter!!
    if (map(range.end, since) != range.start + item.width) return false
    val atStart = range.startIndex == 0
    val atEnd = range.endIndex == list.content.size
    val parent = start.node(start.depth - 1)
    val index = start.index(start.depth - 1)
    if (!parent.canReplace(index + if (atStart) 0 else 1, index + 1, item.content + if (atEnd) emptyList() else listOf(list))) return false
    val from = start.pos
    val to = from + item.width
    val empty = list.with(emptyList())
    val around = (if (atStart) emptyList() else listOf(empty)) + if (atEnd) emptyList() else listOf(empty)
    step(
        TreeStep.Around(
            from - if (atStart) 1 else 0, to + if (atEnd) 1 else 0, from + 1, to - 1,
            TreeSlice(around, if (atStart) 0 else 1, if (atEnd) 0 else 1), if (atStart) 0 else 1,
        ),
    )
    return true
}

/** Tab: the items go into the one before them. A paragraph right after a list goes into its last item. */
internal fun TreeEdit.sinkItems() = sinkItems(NodeKind.TASK_ITEM) || sinkItems(NodeKind.ITEM) || moveIntoItem(NodeKind.ITEM) || moveIntoItem(NodeKind.TASK_ITEM)

/** `sinkListItem`. */
private fun TreeEdit.sinkItems(item: NodeKind): Boolean = attempt {
    val range = from.rangeTo(to) { it.content.firstOrNull()?.kind == item } ?: return@attempt false
    if (range.startIndex == 0) return@attempt false
    val list = range.parent
    val nestsAlready = list.content[range.startIndex - 1].content.last().kind == list.kind
    val inner = TreeNode(item, listOf(TreeNode(list.kind, if (nestsAlready) listOf(TreeNode(item)) else emptyList())))
    val open = if (nestsAlready) 3 else 1
    step(TreeStep.Around(range.start - open, range.end, range.start, range.end, TreeSlice(listOf(inner), open, 0), 1))
    true
}

/** `handleTab` of Tiptap's ListKeymap. */
private fun TreeEdit.moveIntoItem(item: NodeKind): Boolean = attempt {
    val place = caret() ?: return@attempt false
    if (place.parentOffset != 0 || isActive { it.kind == item }) return@attempt false
    val index = place.index(place.depth - 1)
    val list = place.node(place.depth - 1).content.getOrNull(index - 1)?.takeIf { it.kind.isList && it.kind.item == item } ?: return@attempt false
    val last = list.content.last()
    if (!last.canReplace(last.content.size, last.content.size, listOf(place.parent))) return@attempt false
    val start = place.before()
    delete(start, place.after())
    insert(start - 2, place.parent)
    selection = TreeSelection(start - 1)
    true
}

/** The list buttons (`toggleList`). */
internal fun TreeEdit.toggleList(kind: ListKind): Boolean = attempt {
    val list = NodeKind.of(kind)
    val range = from.rangeTo(to) ?: return@attempt false
    val depth = findParent { it.kind.isList }
    if (depth != null && range.depth >= 1 && range.depth - depth <= 1) {
        val current = from.node(depth)
        val pos = from.before(depth)
        if (current.kind == list) return@attempt liftItems(list.item)
        if (current.kind.item == list.item) {
            change(pos) { TreeNode(list, it.content, it.number) }
        } else {
            val converted = converted(current, list) ?: return@attempt false
            val caret = selection
            replaceWith(pos, pos + current.width, listOf(converted))
            // Nothing in it moved.
            selection = caret
        }
        joinLists(list)
        return@attempt true
    }
    if (!canWrapInList(list)) clearNodes()
    if (wrapInList(list)) joinLists(list)
    true
}

/** Another kind of list with the same content, and the lists in it too (`convertListItems`). No item is ticked. */
private fun converted(list: TreeNode, kind: NodeKind): TreeNode? {
    val items = list.content.map { item -> TreeNode(kind.item, item.content.map { if (it.kind.isList) converted(it, kind) ?: return null else it }) }
    return TreeNode(kind, items, list.number).takeIf { it.accepts(items) }
}

/** The list the caret is in and those of its kind right before and after it become one. */
private fun TreeEdit.joinLists(kind: NodeKind) {
    fun join(edge: (TreePos, Int) -> Int) {
        val depth = findParent { it.kind == kind } ?: return
        val pos = edge(from, depth)
        val place = at(pos)
        if (place.nodeBefore?.kind == kind && place.nodeAfter?.kind == kind && canJoin(pos)) join(pos)
    }
    join { place, depth -> place.before(depth) }
    join { place, depth -> place.after(depth) }
}

private fun TreeEdit.listWrapping(list: NodeKind): Pair<TreeRange, List<NodeKind>>? = from.rangeTo(to)?.let { range -> wrappingFor(range, list)?.let { range to it } }
private fun TreeEdit.canWrapInList(list: NodeKind) = listWrapping(list) != null

/** `wrapInList`. Each paragraph starts an item, and what else there is goes into the item before it. */
private fun TreeEdit.wrapInList(list: NodeKind): Boolean {
    val (range, wrap) = listWrapping(list) ?: return false
    val nodes = range.parent.content.subList(range.startIndex, range.endIndex)
    var pos = range.start + wrap.size
    wrap(range, wrap)
    val depth = wrap.size - (wrap.lastIndexOf(list) + 1)
    nodes.forEachIndexed { i, node ->
        if (i > 0 && canSplit(pos, depth)) {
            split(pos, depth)
            pos += 2 * depth
        }
        pos += node.width
    }
    return true
}

// Blocks

/** `clearNodes`: the selected blocks go out of every list and quote they can leave, and become plain paragraphs. */
internal fun TreeEdit.clearNodes() {
    val start = count
    val (from, to) = selection
    var sweeps = 1
    doc.between(from, to) { _, pos, _, _ -> true.also { sweeps = maxOf(sweeps, at(pos).depth + 1) } }
    repeat(sweeps) {
        val since = count
        val nodes = mutableListOf<Pair<TreeNode, Int>>()
        doc.between(map(from, start), map(to, start)) { node, pos, _, _ -> true.also { if (node.kind != NodeKind.TEXT) nodes += node to pos } }
        for ((node, pos) in nodes) {
            val range = at(map(pos, since)).rangeTo(at(map(pos + node.width, since))) ?: continue
            val target = liftTarget(range)
            if (node.kind.isTextblock) {
                val now = at(range.start).nodeAfter
                if (now != null && !now.isSameAs(EMPTY_PARAGRAPH) && EMPTY_PARAGRAPH.accepts(now.content)) change(range.start) { it.become(NodeKind.PARAGRAPH) }
            }
            // The change above keeps every position.
            if (target != null) lift(at(range.from.pos).rangeTo(at(range.to.pos))!!, target)
        }
        if (count == since) return
    }
}

/** Whether [setBlocks] would change anything in the selection. */
private fun TreeEdit.canSetBlocks(made: TreeNode): Boolean {
    var can = false
    // Over several blocks Tiptap takes one that is this already for one it can change.
    val isInOne = !selection.isNode && from.start() == to.start()
    doc.between(selection.from, selection.to) { node, _, parent, index ->
        if (node.kind.isTextblock && !(isInOne && node.isSameAs(made)) && (node.kind == made.kind || parent.canReplaceWith(index, index + 1, made.kind))) can = true
        !can
    }
    return can
}

/** `setNode`: the selected blocks become this. Where the schema does not allow it they leave their lists and quotes first. */
internal fun TreeEdit.setNode(kind: NodeKind, level: HeadingLevel? = null) {
    // One block keeps its alignment.
    val align = if (!selection.isNode && from.start() == to.start()) from.parent.align else null
    val made = TreeNode(kind).become(kind, level, align)
    if (!canSetBlocks(made)) clearNodes()
    setBlocks(selection.from, selection.to, kind, level, align)
}

/** `toggleNode`: this, or a paragraph when the selection already is. */
internal fun TreeEdit.toggleNode(kind: NodeKind, level: HeadingLevel? = null) =
    if (isActive { it.kind == kind && it.level == level }) setNode(NodeKind.PARAGRAPH) else setNode(kind, level)

/** The Quote button (`toggleWrap`). */
internal fun TreeEdit.toggleQuote(): Boolean = attempt {
    val range = from.rangeTo(to) ?: return@attempt false
    if (isActive { it.kind == NodeKind.QUOTE }) lift(range, liftTarget(range) ?: return@attempt false)
    else wrap(range, wrappingFor(range, NodeKind.QUOTE) ?: return@attempt false)
    true
}

/** `setTextAlign`, and `unsetTextAlign` for null. */
internal fun TreeEdit.setAlign(align: NoteTextAlign?) {
    val found = mutableListOf<Int>()
    doc.between(selection.from, selection.to) { node, pos, _, _ ->
        if ((node.kind == NodeKind.PARAGRAPH || node.kind == NodeKind.HEADING) && node.align != align) found += pos
        true
    }
    for (pos in found) change(pos) { it.become(it.kind, it.level, align) }
}

/** `setHorizontalRule`. The caret goes after the rule, where an empty paragraph is made when nothing follows it. */
internal fun TreeEdit.insertRule(): Boolean = attempt {
    var from = if (selection.isNode) selection.to else selection.from
    var to = selection.to
    val place = at(from)
    if (place.parent.kind.isTextblock) {
        val isEmpty = place.parent.contentSize == 0
        if (from == to && isEmpty && place.parent.kind != NodeKind.CODE) {
            from--
            to++
        } else if (place.parentOffset == 0 && !isEmpty) from--
    }
    val since = count
    replaceWith(from, to, listOf(TreeNode(NodeKind.RULE)))
    selectInsertionEnd(since, -1)
    val after = this.to
    if (after.nodeAfter == null) {
        val end = after.end()
        insert(end, EMPTY_PARAGRAPH)
        selection = TreeSelection(end + 1)
    } else {
        selection = near(after.pos)
    }
    true
}

/** `> `, whose text is from [start] until the caret (`wrappingInputRule`). */
internal fun TreeEdit.quoteByRule(start: Int): Boolean = attempt {
    delete(start, selection.to)
    val range = at(start).let { it.rangeTo(it) } ?: return@attempt false
    wrap(range, wrappingFor(range, NodeKind.QUOTE) ?: return@attempt false)
    if (at(start - 1).nodeBefore?.kind == NodeKind.QUOTE && canJoin(start - 1)) join(start - 1)
    true
}

/** Three backticks (`textblockTypeInputRule`). */
internal fun TreeEdit.codeByRule(start: Int): Boolean = attempt {
    val place = at(start)
    val index = place.index(place.depth - 1)
    if (!place.node(place.depth - 1).canReplaceWith(index, index + 1, NodeKind.CODE)) return@attempt false
    delete(start, selection.to)
    setBlocks(start, start, NodeKind.CODE, null, null)
    true
}

/** Three dashes (`nodeInputRule`). */
internal fun TreeEdit.ruleByRule(start: Int): Boolean = attempt {
    val end = selection.to
    val since = count
    insert(start - 1, TreeNode(NodeKind.RULE))
    delete(map(start, since), map(end, since))
    true
}

// Keys

/** Return, outside code. */
internal fun TreeEdit.enter(): Boolean =
    splitItem(NodeKind.TASK_ITEM) || splitItem(NodeKind.ITEM) || paragraphByNode() || liftEmptyBlock() || splitBlock()

/** `splitListItem`. */
private fun TreeEdit.splitItem(item: NodeKind): Boolean = attempt {
    val from = this.from
    if (selection.isNode || from.depth < 2 || from.start() != to.start()) return@attempt false
    val depth = from.depth
    val around = from.node(depth - 1)
    if (around.kind != item) return@attempt false
    if (from.parent.contentSize == 0 && around.content.size == from.indexAfter(depth - 1)) {
        // An empty block at the end of a nested item: the item around the list is split. Otherwise it is lifted, later.
        if (from.node(depth - 3).kind != item || from.index(depth - 2) != from.node(depth - 2).content.size - 1) return@attempt false
        val before = if (from.index(depth - 1) > 0) 1 else if (from.index(depth - 2) > 0) 2 else 3
        var wrap = emptyList<TreeNode>()
        for (d in depth - before downTo depth - 3) wrap = listOf(from.node(d).with(wrap))
        val after = if (from.indexAfter(depth - 1) < from.node(depth - 2).content.size) 1
        else if (from.indexAfter(depth - 2) < from.node(depth - 3).content.size) 2 else 3
        wrap = wrap + TreeNode(item, listOf(EMPTY_PARAGRAPH.become(NodeKind.PARAGRAPH, align = from.parent.align)))
        val start = from.before(depth - (before - 1))
        replace(start, from.after(depth - after), TreeSlice(wrap, 4 - before, 0))
        var caret = -1
        doc.between(start, doc.contentSize) { node, pos, _, _ ->
            if (caret < 0 && node.kind.isTextblock && node.contentSize == 0) caret = pos + 1
            caret < 0
        }
        if (caret >= 0) selection = TreeSelection(caret)
        return@attempt true
    }
    val isAtEnd = to.pos == from.end()
    // The new item's box is not ticked. When the caret was at the start, the words keep their tick and move.
    val isAtStart = from.parentOffset == 0 && from.index(depth - 1) == 0
    val itemStart = from.before(depth - 1)
    val plain = TreeNode(item)
    val second = if (isAtStart) around else plain
    val types = if (isAtEnd) listOf(second, EMPTY_PARAGRAPH.become(NodeKind.PARAGRAPH, align = from.parent.align)) else listOf(second, null)
    delete(from.pos, to.pos)
    if (!canSplit(from.pos, 2)) return@attempt false
    split(from.pos, 2, types)
    if (isAtStart) change(itemStart) { TreeNode(item, it.content) }
    true
}

/** `createParagraphNear`: Return on a rule. */
private fun TreeEdit.paragraphByNode(): Boolean = attempt {
    if (!selection.isNode) return@attempt false
    val isFirst = from.parentOffset == 0 && to.index() < to.parent.content.size
    val side = if (isFirst) selection.from else selection.to
    insert(side, EMPTY_PARAGRAPH)
    selection = TreeSelection(side + 1)
    true
}

private fun TreeEdit.liftEmptyBlock(): Boolean = attempt {
    val place = caret()?.takeIf { it.parent.contentSize == 0 } ?: return@attempt false
    if (place.depth > 1 && place.after() != place.end(place.depth - 1) && canSplit(place.before())) {
        split(place.before())
        return@attempt true
    }
    val range = place.rangeTo(place) ?: return@attempt false
    lift(range, liftTarget(range) ?: return@attempt false)
    true
}

private fun TreeEdit.splitBlock(): Boolean = attempt {
    val from = this.from
    val isAtEnd = to.parentOffset == to.parent.contentSize
    val next = EMPTY_PARAGRAPH.become(NodeKind.PARAGRAPH, align = from.parent.align)
    var types = if (isAtEnd) listOf(next) else null
    val since = count
    if (!selection.isCaret) replaceSelection()
    val pos = map(from.pos, since)
    if (!canSplit(pos, 1, types)) {
        if (types != null || !canSplit(pos, 1, listOf(next))) return@attempt false
        types = listOf(next)
    }
    split(pos, 1, types)
    if (!isAtEnd && from.parentOffset == 0 && from.parent.kind != NodeKind.PARAGRAPH) {
        val first = at(map(from.before(), since))
        if (from.node(from.depth - 1).canReplaceWith(first.index(), first.index() + 1, NodeKind.PARAGRAPH)) change(first.pos) { it.become(NodeKind.PARAGRAPH) }
    }
    true
}

/** `exitCode`: a paragraph after the code. After a selected rule too, which the web's Shift+Return replaces. */
internal fun TreeEdit.exitCode(): Boolean = attempt {
    val end = if (selection.isNode) selection.to else to.after()
    insert(end, EMPTY_PARAGRAPH)
    selection = near(end)
    true
}

/** Backspace with a caret at the start of a block, or on a rule. */
internal fun TreeEdit.backspace(): Boolean {
    if (selection.isNode) return true.also { replaceSelection() }
    // One after the other: the second sees what the first left.
    val inLists = listOf(NodeKind.ITEM, NodeKind.TASK_ITEM).map(::backspaceInList)
    if (true in inLists) return true
    val place = caret() ?: return false
    val isEmpty = place.parent.contentSize == 0
    val isAtStart = find(0, 1)?.from == place.pos
    if (place.parent.kind == NodeKind.CODE && (place.pos == 1 || isEmpty)) return true.also { clearNodes() }
    if (backspaceAtQuote(place)) return true
    if (isEmpty && isAtStart && place.parent.kind != NodeKind.PARAGRAPH) return true.also { clearNodes() }
    return joinBackward() || selectNodeBackward()
}

/** `handleBackspace` of Tiptap's Blockquote: a later block of a quote leaves it, and the text after a quote joins its last text. */
private fun TreeEdit.backspaceAtQuote(place: TreePos): Boolean = attempt {
    val parent = place.node(place.depth - 1)
    val index = place.index(place.depth - 1)
    if (place.parentOffset != 0 || index == 0) return@attempt false
    if (parent.kind == NodeKind.QUOTE) {
        val range = place.rangeTo(place)!!
        lift(range, liftTarget(range) ?: return@attempt false)
        return@attempt true
    }
    val before = parent.content[index - 1]
    if (before.kind != NodeKind.QUOTE || !before.content.last().kind.isTextblock) return@attempt false
    val target = place.before() - 2
    replace(target, place.after(), TreeSlice(place.parent.content, 0, 0))
    selection = TreeSelection(target)
    true
}

/** `handleBackspace` of Tiptap's ListKeymap. */
private fun TreeEdit.backspaceInList(item: NodeKind): Boolean = attempt {
    val place = caret() ?: return@attempt false
    if (place.parentOffset > 0) return@attempt false
    val depth = place.depth - 1
    if (isActive { it.kind == item }) return@attempt place.node(depth).kind == item && place.index(depth) == 0 && liftItems(item)
    // Right after a list: into its last item, at the end of the text there.
    val index = place.index(depth)
    val list = place.node(depth).content.getOrNull(index - 1)?.takeIf { it.kind.isList && it.kind.item == item } ?: return@attempt false
    val listStart = place.before() - list.width
    var end = -1
    list.between(0, list.contentSize, listStart + 1) { node, pos, _, _ -> true.also { if (node.kind == item) end = pos + node.width - 1 } }
    delete(place.before(), place.after())
    insert(end, place.parent)
    selection = TreeSelection(end + 1)
    attempt { joinTextBackward() }
    true
}

private fun cutBefore(place: TreePos): Int? = (place.depth - 1 downTo 0).firstOrNull { place.index(it) > 0 }?.let { place.before(it + 1) }
private fun cutAfter(place: TreePos): Int? = (place.depth - 1 downTo 0).firstOrNull { place.index(it) + 1 < place.node(it).content.size }?.let { place.after(it + 1) }

private fun TreeEdit.joinTextBackward(): Boolean = cutBefore(from)?.let(::joinTextAround) ?: false

private fun TreeEdit.joinTextAround(cut: Int): Boolean = attempt {
    val place = at(cut)
    fun edge(node: TreeNode, next: (TreeNode) -> TreeNode?): Int? {
        val path = generateSequence(node) { if (it.kind.isTextblock) null else next(it) }.toList()
        return path.size.takeIf { path.last().kind.isTextblock }
    }
    val before = cut - (edge(place.nodeBefore!!) { it.content.lastOrNull() } ?: return@attempt false)
    val after = cut + (edge(place.nodeAfter!!) { it.content.firstOrNull() } ?: return@attempt false)
    val step = TreeFitter(at(before), at(after), TreeSlice.EMPTY).fit() ?: return@attempt false
    if (step is TreeStep.Replace && (step.from != before || step.slice.width >= after - before) || step is TreeStep.Around && step.from != before) return@attempt false
    step(step)
    selection = TreeSelection(before)
    true
}

private fun textAt(node: TreeNode, isOnly: Boolean = false, next: (TreeNode) -> TreeNode?): Boolean {
    var scan: TreeNode? = node
    while (scan != null) {
        if (scan.kind.isTextblock) return true
        if (isOnly && scan.content.size != 1) return false
        scan = next(scan)
    }
    return false
}

internal fun TreeEdit.joinBackward(): Boolean = attempt {
    val place = caret()?.takeIf { it.parentOffset == 0 } ?: return@attempt false
    val cut = cutBefore(place)
    if (cut == null) {
        val range = place.rangeTo(place) ?: return@attempt false
        lift(range, liftTarget(range) ?: return@attempt false)
        return@attempt true
    }
    if (deleteBarrier(cut)) return@attempt true
    val before = at(cut).nodeBefore!!
    if (place.parent.contentSize == 0) {
        for (depth in place.depth downTo 1) {
            if (deleteBlock(place, depth)) {
                val since = count - 1
                selection = if (textAt(before) { it.content.lastOrNull() }) find(map(cut, since, -1), -1)!!
                else near(cut - before.width).takeIf { it.isNode && it.from == cut - before.width } ?: selection
                return@attempt true
            }
            if (depth == 1 || place.node(depth - 1).content.size > 1) break
        }
    }
    if (before.kind == NodeKind.RULE && at(cut).depth == place.depth - 1) {
        delete(cut - 1, cut)
        return@attempt true
    }
    false
}

/** Deletes the node around [place] at [depth], if that leaves less than there was. */
private fun TreeEdit.deleteBlock(place: TreePos, depth: Int): Boolean = attempt {
    val from = place.before(depth)
    val to = place.after(depth)
    val since = count
    val width = doc.width
    delete(from, to)
    count > since && doc.width < width
}

private fun TreeEdit.selectNodeBackward(): Boolean {
    val place = caret()?.takeIf { it.parentOffset == 0 } ?: return false
    val cut = cutBefore(place) ?: return false
    if (at(cut).nodeBefore?.kind == NodeKind.RULE) selection = TreeSelection(cut - 1, cut, isNode = true)
    return true
}

private fun TreeEdit.joinMaybeClear(cut: Int): Boolean = attempt {
    val place = at(cut)
    val before = place.nodeBefore ?: return@attempt false
    val after = place.nodeAfter ?: return@attempt false
    val index = place.index()
    if (!before.kind.isLike(after.kind)) return@attempt false
    if (before.contentSize == 0 && place.parent.canReplace(index - 1, index)) {
        delete(cut - before.width, cut)
        return@attempt true
    }
    if (!place.parent.canReplace(index, index + 1) || !(after.kind.isTextblock || canJoin(cut))) return@attempt false
    join(cut)
    true
}

/** `deleteBarrier`: makes the block after [cut] join what is before it, move into that, or come one level closer. */
private fun TreeEdit.deleteBarrier(cut: Int): Boolean = joinMaybeClear(cut) || attempt {
    val place = at(cut)
    val before = place.nodeBefore!!
    val after = place.nodeAfter!!
    val canDeleteAfter = place.parent.canReplace(place.index(), place.index() + 1)
    val wrap = if (canDeleteAfter) before.matchAt(before.content.size).wrappingFor(after.kind) else null
    if (wrap != null) {
        val end = cut + after.width
        val around = listOf(before.with(wrap.foldRight(emptyList()) { kind, inner -> listOf(TreeNode(kind, inner)) }))
        step(TreeStep.Around(cut - 1, end, cut, end, TreeSlice(around, 1, 0), wrap.size))
        val joinAt = end + 2 * wrap.size
        if (at(joinAt).nodeAfter?.kind == before.kind && canJoin(joinAt)) join(joinAt)
        return@attempt true
    }

    val next = find(cut, 1)
    val range = next?.let { at(it.from).rangeTo(at(it.to)) }
    val target = range?.let(::liftTarget)
    if (target != null && target >= place.depth) {
        lift(range, target)
        return@attempt true
    }

    if (canDeleteAfter && textAt(after, isOnly = true) { it.content.firstOrNull() } && textAt(before) { it.content.lastOrNull() }) {
        val open = generateSequence(before) { if (it.kind.isTextblock) null else it.content.last() }.toList()
        val texts = generateSequence(after) { if (it.kind.isTextblock) null else it.content.first() }.toList()
        if (open.last().kind == NodeKind.CODE && texts.last().kind != NodeKind.CODE && texts.last().content.any { text -> text.marks.any { it and MarkBits.BREAK != 0 } }) return@attempt false
        val end = open.foldRight(emptyList<TreeNode>()) { node, inner -> listOf(node.with(inner)) }
        step(TreeStep.Around(cut - open.size, cut + after.width, cut + texts.size, cut + after.width - texts.size, TreeSlice(end, open.size, 0), 0))
        return@attempt true
    }
    false
}

/** Delete with a caret at the end of a block, or on a rule. */
internal fun TreeEdit.deleteForward(): Boolean {
    if (selection.isNode) return true.also { replaceSelection() }
    if (hoistNestedList(NodeKind.TASK_ITEM) || hoistNestedList(NodeKind.ITEM)) return true
    val inLists = listOf(NodeKind.ITEM, NodeKind.TASK_ITEM).map(::deleteInList)
    if (true in inLists) return true
    val place = caret() ?: return false
    if (place.parent.contentSize == 0) {
        val since = count
        delete(place.before(), place.after())
        return count > since || selectNodeForward(place)
    }
    return joinForward() || selectNodeForward(place)
}

/** `hoistBranchingNestedList`: before a nested list with an item of more than one block, its items go out after the caret's item. */
private fun TreeEdit.hoistNestedList(item: NodeKind): Boolean = attempt {
    val place = caret() ?: return@attempt false
    val depth = (place.depth downTo 1).firstOrNull { place.node(it).kind == item } ?: return@attempt false
    val next = place.node(depth).content.getOrNull(place.index(depth) + 1)?.takeIf { it.kind.isList && it.kind.item == item } ?: return@attempt false
    if (next.content.none { it.content.size > 1 }) return@attempt false
    val list = at(place.after()).nodeAfter?.takeIf { it.kind.isList && it.kind.item == item } ?: return@attempt false
    val since = count
    val caret = selection
    delete(place.after(), place.after() + list.width)
    replaceWith(map(place.after(depth), since), map(place.after(depth), since), list.content)
    selection = caret
    true
}

/** The nearest such node around a position, no deeper than Tiptap looks. */
private fun TreeEdit.depthAt(pos: Int, kind: NodeKind): Int {
    if (pos > doc.contentSize) return 0
    val place = at(pos)
    return (minOf(20, place.depth) downTo 1).firstOrNull { place.node(it).kind == kind } ?: 0
}

/** `handleDelete` of Tiptap's ListKeymap. */
private fun TreeEdit.deleteInList(item: NodeKind): Boolean {
    val place = caret() ?: return false
    val depth = findParent { it.kind == item } ?: return false
    if (place.pos + 1 != at(place.before(depth) + 1).end()) return false
    // Tiptap looks four positions on, for an item one level deeper or higher.
    val nextDepth = depthAt(place.pos - (place.depth - depth) + 4, item)
    return when {
        nextDepth > depth -> attempt {
            selection = TreeSelection(place.pos + 4)
            val range = from.rangeTo(to) ?: return@attempt false
            lift(range, liftTarget(range) ?: return@attempt false)
            joinBackward()
        }
        nextDepth in 1 until depth -> cutAfter(place)?.let(::joinTextAround) ?: false
        else -> null
    } ?: attempt {
        val point = joinPointAfter(place.pos) ?: return@attempt false
        val target = at(point)
        if (target.nodeBefore == null || target.nodeAfter == null) return@attempt false
        join(point, 2)
        true
    }
}

private fun TreeEdit.joinForward(): Boolean = attempt {
    val place = caret() ?: return@attempt false
    val cut = cutAfter(place) ?: return@attempt false
    if (deleteBarrier(cut)) return@attempt true
    if (at(cut).nodeAfter?.kind == NodeKind.RULE && at(cut).depth == place.depth - 1) {
        delete(cut, cut + 1)
        return@attempt true
    }
    false
}

private fun TreeEdit.selectNodeForward(place: TreePos): Boolean {
    val cut = cutAfter(place) ?: return false
    if (at(cut).nodeAfter?.kind == NodeKind.RULE) selection = TreeSelection(cut, cut + 1, isNode = true)
    return true
}

/** A paste of one rule and nothing else (`replaceSelectionWith`). At the edge of a block it goes beside it. */
internal fun TreeEdit.replaceSelectionWithRule() {
    var (from, to) = selection
    if (from == to && at(from).parent.contentSize > 0) ruleBeside(from)?.let {
        from = it
        to = it
    }
    val since = count
    replaceRange(from, to, TreeSlice(listOf(TreeNode(NodeKind.RULE)), 0, 0))
    selectInsertionEnd(since, 1)
}

/** `insertPoint`. */
private fun TreeEdit.ruleBeside(pos: Int): Int? {
    val place = at(pos)
    if (place.parent.canReplaceWith(place.index(), place.index(), NodeKind.RULE)) return pos
    if (place.parentOffset == 0) for (d in place.depth - 1 downTo 0) {
        val index = place.index(d)
        if (place.node(d).canReplaceWith(index, index, NodeKind.RULE)) return place.before(d + 1)
        if (index > 0) return null
    }
    if (place.parentOffset == place.parent.contentSize) for (d in place.depth - 1 downTo 0) {
        val index = place.indexAfter(d)
        if (place.node(d).canReplaceWith(index, index, NodeKind.RULE)) return place.after(d + 1)
        if (index < place.node(d).content.size) return null
    }
    return null
}
