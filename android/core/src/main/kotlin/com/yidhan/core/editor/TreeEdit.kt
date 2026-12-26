package com.yidhan.core.editor

import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.NoteTextAlign

/** One change to a tree. [ranges] are where it starts, and how long that was and is now: ProseMirror's `StepMap`. */
internal sealed class TreeStep(val ranges: List<IntArray>) {
    class Replace(val from: Int, val to: Int, val slice: TreeSlice) : TreeStep(listOf(intArrayOf(from, to - from, slice.width)))

    /** Replaces the two sides of [gapFrom] until [gapTo], which goes into the slice at [insert]. */
    class Around(val from: Int, val to: Int, val gapFrom: Int, val gapTo: Int, val slice: TreeSlice, val insert: Int) :
        TreeStep(listOf(intArrayOf(from, gapFrom - from, insert), intArrayOf(gapTo, to - gapTo, slice.width - insert)))

    fun apply(doc: TreeNode): TreeNode = when (this) {
        is Replace -> doc.replaced(from, to, slice)
        is Around -> {
            val gap = doc.slice(gapFrom, gapTo)
            if (gap.openStart > 0 || gap.openEnd > 0) throw TreeRefusal("the gap is not flat")
            doc.replaced(from, to, slice.withInserted(insert, gap.content) ?: throw TreeRefusal("the content does not fit in the gap"))
        }
    }

    /** Where a position is after the change. At a place where something was put in, a negative [side] keeps it before that. */
    fun map(pos: Int, side: Int): Int {
        var moved = 0
        for ((start, old, new) in ranges) {
            if (start > pos) break
            if (pos <= start + old) {
                val goes = if (old == 0) side else if (pos == start) -1 else if (pos == start + old) 1 else side
                return start + moved + if (goes < 0) 0 else new
            }
            moved += new - old
        }
        return pos + moved
    }
}

private operator fun IntArray.component1() = this[0]
private operator fun IntArray.component2() = this[1]
private operator fun IntArray.component3() = this[2]

/** What is selected: text, or with [isNode] the one node between the two. The editor lets only a rule be selected so. */
internal data class TreeSelection(val from: Int, val to: Int = from, val isNode: Boolean = false) {
    val isCaret get() = from == to
}

/**
 * A tree while a command changes it, and the selection, which follows (ProseMirror's `Transform`).
 * A change that is not valid throws [TreeRefusal].
 */
internal class TreeEdit(doc: TreeNode, selection: TreeSelection) {
    var doc = doc
        private set
    private val steps = mutableListOf<TreeStep>()

    /** How many changes there were, for [map]. */
    val count get() = steps.size

    var selection = selection
    val from get() = at(selection.from)
    val to get() = at(selection.to)

    fun at(pos: Int) = TreePos.of(doc, pos)

    fun step(step: TreeStep) {
        doc = step.apply(doc)
        steps += step
        val from = step.map(selection.from, 1)
        val to = step.map(selection.to, 1)
        selection = when {
            selection.isNode -> if (at(from).nodeAfter?.kind == NodeKind.RULE) TreeSelection(from, from + 1, isNode = true) else near(from)
            !at(to).parent.kind.isTextblock -> near(to)
            else -> TreeSelection(if (at(from).parent.kind.isTextblock) from else to, to)
        }
    }

    /** Where a position from [since] changes ago is now. */
    fun map(pos: Int, since: Int = 0, side: Int = 1): Int = steps.drop(since).fold(pos) { at, step -> step.map(at, side) }

    /** Runs [change], and takes it back when it returns false or the schema refuses it. */
    inline fun attempt(change: () -> Boolean): Boolean {
        val doc = this.doc
        val selection = this.selection
        val count = steps.size
        val isDone = try { change() } catch (_: TreeRefusal) { false }
        if (!isDone) restore(doc, selection, count)
        return isDone
    }

    private fun restore(doc: TreeNode, selection: TreeSelection, count: Int) {
        this.doc = doc
        while (steps.size > count) steps.removeAt(steps.lastIndex)
        this.selection = selection
    }

    // Selections

    /** The place for a caret nearest to a position, looking forward first, or back first with a negative [side]. */
    fun near(pos: Int, side: Int = 1): TreeSelection = find(pos, side) ?: find(pos, -side) ?: TreeSelection(0, 0)

    /** The nearest place in one direction: in a text block, or a rule. */
    fun find(pos: Int, side: Int): TreeSelection? {
        val place = at(pos)
        if (place.parent.kind.isTextblock) return TreeSelection(pos)
        findIn(place.parent, pos, place.index(), side)?.let { return it }
        for (depth in place.depth - 1 downTo 0) {
            val found = if (side < 0) findIn(place.node(depth), place.before(depth + 1), place.index(depth), side)
            else findIn(place.node(depth), place.after(depth + 1), place.index(depth) + 1, side)
            if (found != null) return found
        }
        return null
    }

    private fun findIn(node: TreeNode, start: Int, index: Int, side: Int): TreeSelection? {
        if (node.kind.isTextblock) return TreeSelection(start)
        var pos = start
        var i = if (side > 0) index else index - 1
        while (i in node.content.indices) {
            val child = node.content[i]
            if (child.kind == NodeKind.RULE) return (if (side < 0) pos - 1 else pos).let { TreeSelection(it, it + 1, isNode = true) }
            findIn(child, pos + side, if (side < 0) child.content.size else 0, side)?.let { return it }
            pos += child.width * side
            i += side
        }
        return null
    }

    /** After a delete or a paste: the caret goes to the end of what the last change put in. */
    fun selectInsertionEnd(since: Int, side: Int) {
        if (steps.size <= since) return
        val (start, _, new) = steps.last().ranges.first()
        selection = near(start + new, side)
    }

    // Replacing

    fun replace(from: Int, to: Int, slice: TreeSlice = TreeSlice.EMPTY) {
        if (from == to && slice.width == 0) return
        val left = at(from)
        val right = at(to)
        if (fitsTrivially(left, right, slice)) step(TreeStep.Replace(from, to, slice))
        else TreeFitter(left, right, slice).fit()?.let(::step)
    }

    fun replaceWith(from: Int, to: Int, content: List<TreeNode>) = replace(from, to, TreeSlice(content, 0, 0))
    fun insert(pos: Int, node: TreeNode) = replaceWith(pos, pos, listOf(node))
    fun delete(from: Int, to: Int) = replace(from, to)

    private fun fitsTrivially(from: TreePos, to: TreePos, slice: TreeSlice) = slice.openStart == 0 && slice.openEnd == 0 &&
        from.start() == to.start() && from.parent.canReplace(from.index(), to.index(), slice.content)

    /** What the web does with the selection when something is typed or pasted over it, or it is deleted. */
    fun replaceSelection(slice: TreeSlice = TreeSlice.EMPTY) {
        var last = slice.content.lastOrNull()
        var parent: TreeNode? = null
        repeat(slice.openEnd) {
            parent = last
            last = last?.content?.lastOrNull()
        }
        val since = count
        replaceRange(selection.from, selection.to, slice)
        selectInsertionEnd(since, if (if (last != null) last.kind == NodeKind.TEXT else parent?.kind?.isTextblock == true) -1 else 1)
    }

    /** `replaceRange`: a paste that starts with a heading, a quote or an item keeps it when it goes in at the start of a block. */
    fun replaceRange(from: Int, to: Int, slice: TreeSlice) {
        if (slice.width == 0) return deleteRange(from, to)
        val left = at(from)
        val right = at(to)
        if (fitsTrivially(left, right, slice)) return step(TreeStep.Replace(from, to, slice))

        val targets = coveredDepths(left, right).toMutableList()
        if (targets.lastOrNull() == 0) targets.removeAt(targets.lastIndex)
        // Negative depths replace from before the node at that depth, but only up to [to].
        var preferred = -(left.depth + 1)
        targets.add(0, preferred)
        var pos = left.pos - 1
        for (d in left.depth downTo 1) {
            if (left.node(d).kind.isDefining) break
            if (d in targets) preferred = d
            else if (left.before(d) == pos) targets.add(1, -d)
            pos--
        }
        val preferredIndex = targets.indexOf(preferred)

        val leftNodes = mutableListOf<TreeNode?>()
        var content = slice.content
        for (i in 0..slice.openStart) {
            val node = content.firstOrNull()
            leftNodes += node
            content = node?.content.orEmpty()
        }
        var preferredDepth = slice.openStart
        for (d in preferredDepth - 1 downTo 0) {
            val node = leftNodes[d]!!
            if (node.kind.isDefining && !node.isSameAs(left.node(kotlin.math.abs(preferred) - 1))) preferredDepth = d
            else if (node.kind.isDefining || !node.kind.isTextblock) break
        }

        for (j in slice.openStart downTo 0) {
            val openDepth = (j + preferredDepth + 1) % (slice.openStart + 1)
            val insert = leftNodes[openDepth] ?: continue
            for (i in targets.indices) {
                val target = targets[(i + preferredIndex) % targets.size]
                val depth = kotlin.math.abs(target)
                val parent = left.node(depth - 1)
                val index = left.index(depth - 1)
                if (parent.canReplaceWith(index, index, insert.kind)) {
                    val closed = closeContent(slice.content, 0, slice.openStart, openDepth, null)
                    return replace(left.before(depth), if (target < 0) to else right.after(depth), TreeSlice(closed, openDepth, slice.openEnd))
                }
            }
        }

        val since = count
        var start = from
        var end = to
        for (depth in targets.reversed()) {
            replace(start, end, slice)
            if (count > since) break
            if (depth < 0) continue
            start = left.before(depth)
            end = right.after(depth)
        }
    }

    private fun closeContent(content: List<TreeNode>, depth: Int, oldOpen: Int, newOpen: Int, parent: TreeNode?): List<TreeNode> {
        var closed = content
        if (depth < oldOpen) {
            val first = closed[0]
            closed = closed.replacing(0, first.with(closeContent(first.content, depth + 1, oldOpen, newOpen, first)))
        }
        if (depth > newOpen) {
            val match = parent!!.matchAt(0)
            val start = (match.fillBefore(closed, false) ?: throw TreeRefusal("nothing fills ${parent.kind}")) + closed
            closed = start + match.next(start)!!.fillBefore(emptyList(), true)!!
        }
        return closed
    }

    /** `deleteRange`: a node covered whole goes too, not only what is in it. */
    fun deleteRange(start: Int, end: Int) {
        var from = start
        var to = end
        var left = at(from)
        var right = at(to)
        if (left.parent.kind.isTextblock && right.parent.kind.isTextblock && left.start() != right.start() && left.parentOffset == 0 && right.parentOffset == 0) {
            for (d in left.depth downTo 1) if (from == left.start(d)) from = left.before(d) else break
            for (d in right.depth downTo 1) if (to == right.start(d)) to = right.before(d) else break
            left = at(from)
            right = at(to)
        }
        val covered = coveredDepths(left, right)
        for ((i, depth) in covered.withIndex()) {
            val isLast = i == covered.lastIndex
            if (isLast && depth == 0 || left.node(depth).kind.isTextblock) return delete(left.start(depth), right.end(depth))
            if (depth > 0 && (isLast || left.node(depth - 1).canReplace(left.index(depth - 1), right.indexAfter(depth - 1)))) {
                return delete(left.before(depth), right.after(depth))
            }
        }
        for (d in 1..minOf(left.depth, right.depth)) {
            if (from - left.start(d) == left.depth - d && to > left.end(d) && right.end(d) - to != right.depth - d &&
                left.start(d - 1) == right.start(d - 1) && left.node(d - 1).canReplace(left.index(d - 1), right.index(d - 1))
            ) return delete(left.before(d), to)
        }
        delete(from, to)
    }

    /** The depths at which the two positions are at the edges of all there is. */
    private fun coveredDepths(from: TreePos, to: TreePos): List<Int> = buildList {
        for (d in minOf(from.depth, to.depth) downTo 0) {
            val start = from.start(d)
            if (start < from.pos - (from.depth - d) || to.end(d) > to.pos + (to.depth - d)) break
            val isAcrossText = d > 0 && d == from.depth && d == to.depth && from.parent.kind.isTextblock && to.parent.kind.isTextblock && to.start(d - 1) == start - 1
            if (start == to.start(d) || isAcrossText) add(d)
        }
    }

    // Structure

    private fun canCut(node: TreeNode, start: Int, end: Int) =
        (start == 0 || node.canReplace(start, node.content.size)) && (end == node.content.size || node.canReplace(0, end))

    /** How far out the nodes of [range] can go, as the depth of the node they go into, or null when they cannot. */
    fun liftTarget(range: TreeRange): Int? {
        val content = range.parent.content.subList(range.startIndex, range.endIndex)
        var before = 0
        var after = 0
        for (depth in range.depth downTo 0) {
            val node = range.from.node(depth)
            val index = range.from.index(depth) + before
            val endIndex = range.to.indexAfter(depth) - after
            if (depth < range.depth && node.canReplace(index, endIndex, content)) return depth
            if (depth == 0 || !canCut(node, index, endIndex)) break
            if (index > 0) before = 1
            if (endIndex < node.content.size) after = 1
        }
        return null
    }

    fun lift(range: TreeRange, target: Int) {
        val gapStart = range.from.before(range.depth + 1)
        val gapEnd = range.to.after(range.depth + 1)
        var start = gapStart
        var end = gapEnd
        var before = emptyList<TreeNode>()
        var openStart = 0
        for (d in range.depth downTo target + 1) {
            if (openStart > 0 || range.from.index(d) > 0) {
                before = listOf(range.from.node(d).with(before))
                openStart++
            } else {
                start--
            }
        }
        var after = emptyList<TreeNode>()
        var openEnd = 0
        for (d in range.depth downTo target + 1) {
            if (openEnd > 0 || range.to.after(d + 1) < range.to.end(d)) {
                after = listOf(range.to.node(d).with(after))
                openEnd++
            } else {
                end++
            }
        }
        step(TreeStep.Around(start, end, gapStart, gapEnd, TreeSlice(before + after, openStart, openEnd), before.width - openStart))
    }

    /** The nodes to put around those of [range] for them to be in a [kind], outermost first, or null. */
    fun wrappingFor(range: TreeRange, kind: NodeKind): List<NodeKind>? {
        val around = range.parent.matchAt(range.startIndex).wrappingFor(kind) ?: return null
        if (!range.parent.canReplaceWith(range.startIndex, range.endIndex, around.firstOrNull() ?: kind)) return null
        val content = range.parent.content.subList(range.startIndex, range.endIndex)
        val inside = ContentMatch(kind, false).wrappingFor(content[0].kind) ?: return null
        val fits = ContentMatch(inside.lastOrNull() ?: kind, false).next(content)?.isValidEnd == true
        return if (fits) around + kind + inside else null
    }

    fun wrap(range: TreeRange, kinds: List<NodeKind>) {
        val around = kinds.foldRight(emptyList<TreeNode>()) { kind, inner -> listOf(TreeNode(kind, inner)) }
        step(TreeStep.Around(range.start, range.end, range.start, range.end, TreeSlice(around, 0, 0), kinds.size))
    }

    /** [after] is the kinds of the second halves, outermost first, where they differ from the first ones. */
    fun canSplit(pos: Int, depth: Int = 1, after: List<TreeNode?>? = null): Boolean {
        val place = at(pos)
        val base = place.depth - depth
        val rest = place.parent.content.drop(place.index())
        if (base < 0 || !place.parent.canReplace(place.index(), place.parent.content.size) || !(after?.last() ?: place.parent).accepts(rest)) return false
        var i = depth - 2
        for (d in place.depth - 1 downTo base + 1) {
            val node = place.node(d)
            val index = place.index(d)
            var tail = node.content.drop(index)
            after?.get(i + 1)?.let { tail = tail.replacing(0, it) }
            if (!node.canReplace(index + 1, node.content.size) || !(after?.get(i) ?: node).accepts(tail)) return false
            i--
        }
        val index = place.indexAfter(base)
        return place.node(base).canReplaceWith(index, index, (after?.first() ?: place.node(base + 1)).kind)
    }

    fun split(pos: Int, depth: Int = 1, after: List<TreeNode?>? = null) {
        val place = at(pos)
        var before = emptyList<TreeNode>()
        var second = emptyList<TreeNode>()
        for (i in depth - 1 downTo 0) {
            val node = place.node(place.depth - (depth - 1 - i))
            before = listOf(node.with(before))
            second = listOf((after?.get(i) ?: node).with(second))
        }
        step(TreeStep.Replace(pos, pos, TreeSlice(before + second, depth, depth)))
    }

    fun canJoin(pos: Int): Boolean {
        val place = at(pos)
        val before = place.nodeBefore ?: return false
        val after = place.nodeAfter ?: return false
        return !before.kind.isLeaf && before.matchAt(before.content.size).next(after.content)?.isValidEnd == true &&
            place.parent.canReplace(place.index(), place.index() + 1)
    }

    fun join(pos: Int, depth: Int = 1) {
        if (hasContentBetween(pos - depth, pos + depth)) throw TreeRefusal("a join would lose content")
        step(TreeStep.Replace(pos - depth, pos + depth, TreeSlice.EMPTY))
    }

    private fun hasContentBetween(from: Int, to: Int): Boolean {
        val left = at(from)
        var distance = to - from
        var depth = left.depth
        while (distance > 0 && depth > 0 && left.indexAfter(depth) == left.node(depth).content.size) {
            depth--
            distance--
        }
        var next = left.node(depth).content.getOrNull(left.indexAfter(depth))
        while (distance > 0) {
            if (next == null || next.kind.isLeaf) return true
            next = next.content.firstOrNull()
            distance--
        }
        return false
    }

    /** The position one can join blocks at that is nearest after [pos]. */
    fun joinPointAfter(pos: Int): Int? {
        val place = at(pos)
        var point = pos
        for (d in place.depth downTo 0) {
            val index = if (d == place.depth) place.index(d) else place.index(d) + 1
            val before = if (d == place.depth) place.nodeBefore else place.node(d + 1)
            val after = if (d == place.depth) place.nodeAfter else place.node(d).content.getOrNull(index)
            if (before != null && after != null && !before.kind.isTextblock && !before.kind.isLeaf &&
                before.matchAt(before.content.size).next(after.content)?.isValidEnd == true && place.node(d).canReplace(index, index + 1)
            ) return point
            if (d == 0) break
            point = place.after(d)
        }
        return null
    }

    /** Puts another node of the same content in the place of the one at [pos]. */
    fun change(pos: Int, make: (TreeNode) -> TreeNode) {
        val node = at(pos).nodeAfter ?: throw TreeRefusal("no node at $pos")
        val new = make(node)
        if (!new.accepts(new.content)) throw TreeRefusal("${new.kind} does not take that")
        // The content stays where it is, so that a selection in it does too.
        step(TreeStep.Around(pos, pos + node.width, pos + 1, pos + node.width - 1, TreeSlice(listOf(new.with(emptyList())), 0, 0), 1))
    }

    /** Makes each text block from [from] until [to] this one, where the schema allows it. Text that becomes code loses its marks. */
    fun setBlocks(from: Int, to: Int, kind: NodeKind, level: HeadingLevel?, align: NoteTextAlign?) {
        val made = TreeNode(kind).become(kind, level, align)
        val found = mutableListOf<Int>()
        doc.between(from, to) { node, pos, parent, index ->
            if (node.kind.isTextblock && !node.isSameAs(made) && parent.canReplaceWith(index, index + 1, kind)) found += pos
            !node.kind.isTextblock
        }
        for (pos in found) change(pos) { it.become(kind, level, align) }
    }
}
