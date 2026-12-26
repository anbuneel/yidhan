package com.yidhan.core.editor

/**
 * Finds a way to put a slice between two positions so that the result is valid, as ProseMirror does for a
 * delete and a paste (`Fitter` in `prosemirror-transform`). The names are its own, so the two can be
 * read side by side.
 */
internal class TreeFitter(private val from: TreePos, private val to: TreePos, private var unplaced: TreeSlice) {
    /** The open node at each depth of what is placed so far, and what it can take next. */
    private class Frontier(val kind: NodeKind, var match: ContentMatch)

    private class Fittable(val sliceDepth: Int, val frontierDepth: Int, val parent: TreeNode?, val inject: List<TreeNode>? = null, val wrap: List<NodeKind>? = null)

    private val frontier = (0..from.depth).mapTo(mutableListOf()) { Frontier(from.node(it).kind, from.node(it).matchAt(from.indexAfter(it))) }
    private var placed: List<TreeNode> = (1..from.depth).reversed().fold(emptyList()) { inner, depth -> listOf(from.node(depth).with(inner)) }
    private val depth get() = frontier.lastIndex

    fun fit(): TreeStep? {
        while (unplaced.width > 0) {
            val fit = findFittable()
            if (fit != null) placeNodes(fit) else if (!openMore()) dropNode()
        }
        // Text right after what is replaced goes on in the text before it. The step then moves that text too.
        val moveInline = mustMoveInline()
        val placedSize = placed.width - depth - from.depth
        val end = close(if (moveInline < 0) to else TreePos.of(from.node(0), moveInline)) ?: return null

        var content = placed
        var openStart = from.depth
        var openEnd = end.depth
        while (openStart > 0 && openEnd > 0 && content.size == 1) {
            content = content[0].content
            openStart--
            openEnd--
        }
        val slice = TreeSlice(content, openStart, openEnd)
        return when {
            moveInline > -1 -> TreeStep.Around(from.pos, moveInline, to.pos, to.end(), slice, placedSize)
            slice.width > 0 || from.pos != to.pos -> TreeStep.Replace(from.pos, end.pos, slice)
            else -> null
        }
    }

    private fun findFittable(): Fittable? {
        for (pass in 1..2) for (sliceDepth in unplaced.openStart downTo 0) {
            val parent = if (sliceDepth > 0) contentAt(unplaced.content, sliceDepth - 1).first() else null
            val first = (parent?.content ?: unplaced.content).firstOrNull()
            for (frontierDepth in depth downTo 0) {
                val open = frontier[frontierDepth]
                if (pass == 1) {
                    if (first == null) {
                        if (parent != null && open.kind.isLike(parent.kind)) return Fittable(sliceDepth, frontierDepth, parent)
                    } else {
                        if (open.match.next(first.kind) != null) return Fittable(sliceDepth, frontierDepth, parent)
                        open.match.fillBefore(listOf(first), false)?.let { return Fittable(sliceDepth, frontierDepth, parent, inject = it) }
                    }
                } else if (first != null) {
                    open.match.wrappingFor(first.kind)?.let { return Fittable(sliceDepth, frontierDepth, parent, wrap = it) }
                }
                if (parent != null && open.match.next(parent.kind) != null) break
            }
        }
        return null
    }

    private fun openMore(): Boolean {
        val (content, openStart, openEnd) = unplaced
        if (maxOpen(content) { it.firstOrNull() } <= openStart) return false
        val opensEnd = unplaced.width > 1 && maxOpen(content) { it.lastOrNull() } > openEnd
        unplaced = TreeSlice(content, openStart + 1, if (opensEnd) openEnd + 1 else openEnd)
        return true
    }

    private fun dropNode() {
        val (content, openStart, openEnd) = unplaced
        val inner = contentAt(content, openStart)
        unplaced = if (inner.size <= 1 && openStart > 0) {
            val openAtEnd = content.width - openStart <= openStart + inner.width
            TreeSlice(dropFrom(content, openStart - 1, 1), openStart - 1, if (openAtEnd) openStart - 1 else openEnd)
        } else {
            TreeSlice(dropFrom(content, openStart, 1), openStart, openEnd)
        }
    }

    private fun placeNodes(fit: Fittable) {
        while (depth > fit.frontierDepth) closeFrontier()
        fit.wrap?.forEach { openFrontier(TreeNode(it)) }

        val slice = unplaced
        val sliceDepth = fit.sliceDepth
        val fragment = fit.parent?.content ?: slice.content
        val openStart = slice.openStart - sliceDepth
        var taken = 0
        val add = mutableListOf<TreeNode>()
        // With nodes just wrapped around this place nothing fits here. The next round then finds the inner one.
        val target = frontier[fit.frontierDepth]
        var match = target.match
        fit.inject?.let {
            add += it
            match = match.next(it)!!
        }
        // How many nodes are open at the end of the fragment. At 0 only its parent is, and below that nothing.
        var openEndCount = fragment.width + sliceDepth - (slice.content.width - slice.openEnd)
        while (taken < fragment.size) {
            val next = fragment[taken]
            val matches = match.next(next.kind) ?: break
            taken++
            // An open node with nothing in it is dropped.
            if (taken > 1 || openStart == 0 || next.contentSize > 0) {
                match = matches
                add += closeNodeStart(next, if (taken == 1) openStart else 0, if (taken == fragment.size) openEndCount else -1)
            }
        }
        val toEnd = taken == fragment.size
        if (!toEnd) openEndCount = -1

        placed = addTo(placed, fit.frontierDepth, add)
        target.match = match

        if (toEnd && openEndCount < 0 && fit.parent != null && fit.parent.kind == frontier[depth].kind && frontier.size > 1) closeFrontier()
        var open = add.lastOrNull()
        for (i in 0 until openEndCount) {
            val node = open ?: break
            frontier += Frontier(node.kind, node.matchAt(node.content.size))
            open = node.content.lastOrNull()
        }

        unplaced = when {
            !toEnd -> TreeSlice(dropFrom(slice.content, sliceDepth, taken), sliceDepth, slice.openEnd)
            sliceDepth == 0 -> TreeSlice.EMPTY
            else -> TreeSlice(dropFrom(slice.content, sliceDepth - 1, 1), sliceDepth - 1, if (openEndCount < 0) slice.openEnd else sliceDepth - 1)
        }
    }

    private fun mustMoveInline(): Int {
        if (!to.parent.kind.isTextblock) return -1
        val top = frontier[depth]
        if (!top.kind.isTextblock || contentAfterFits(to, to.depth, top.kind, top.match, false) == null ||
            to.depth == depth && findCloseLevel(to)?.depth == depth
        ) return -1
        var depth = to.depth
        var after = to.after(depth)
        while (depth > 1 && after == to.end(--depth)) after++
        return after
    }

    private class CloseLevel(val depth: Int, val fit: List<TreeNode>, val move: TreePos)

    private fun findCloseLevel(to: TreePos): CloseLevel? {
        scan@ for (i in minOf(depth, to.depth) downTo 0) {
            val open = frontier[i]
            val dropInner = i < to.depth && to.end(i + 1) == to.pos + (to.depth - (i + 1))
            val fit = contentAfterFits(to, i, open.kind, open.match, dropInner) ?: continue
            for (d in i - 1 downTo 0) {
                val outer = frontier[d]
                val matches = contentAfterFits(to, d, outer.kind, outer.match, true)
                if (matches == null || matches.isNotEmpty()) continue@scan
            }
            return CloseLevel(i, fit, if (dropInner) TreePos.of(to.node(0), to.after(i + 1)) else to)
        }
        return null
    }

    private fun close(to: TreePos): TreePos? {
        val close = findCloseLevel(to) ?: return null
        while (depth > close.depth) closeFrontier()
        if (close.fit.isNotEmpty()) placed = addTo(placed, close.depth, close.fit)
        for (d in close.depth + 1..close.move.depth) {
            val node = close.move.node(d)
            val rest = node.content.drop(close.move.index(d))
            openFrontier(node.with(ContentMatch(node.kind, false).fillBefore(rest, true)!!))
        }
        return close.move
    }

    private fun openFrontier(node: TreeNode) {
        val top = frontier[depth]
        // What filled this place first may not be counted yet.
        top.match = top.match.next(node.kind) ?: ContentMatch(top.kind, true)
        placed = addTo(placed, depth, listOf(node))
        frontier += Frontier(node.kind, ContentMatch(node.kind, false))
    }

    private fun closeFrontier() {
        val open = frontier.removeAt(frontier.lastIndex)
        val add = open.match.fillBefore(emptyList(), true)!!
        if (add.isNotEmpty()) placed = addTo(placed, frontier.size, add)
    }

    private operator fun TreeSlice.component1() = content
    private operator fun TreeSlice.component2() = openStart
    private operator fun TreeSlice.component3() = openEnd

    companion object {
        private fun maxOpen(content: List<TreeNode>, next: (List<TreeNode>) -> TreeNode?): Int =
            generateSequence(next(content)) { next(it.content) }.takeWhile { !it.kind.isLeaf }.count()

        private fun dropFrom(content: List<TreeNode>, depth: Int, count: Int): List<TreeNode> =
            if (depth == 0) content.drop(count) else content.replacing(0, content[0].with(dropFrom(content[0].content, depth - 1, count)))

        private fun addTo(content: List<TreeNode>, depth: Int, add: List<TreeNode>): List<TreeNode> =
            if (depth == 0) content + add else content.replacing(content.lastIndex, content.last().with(addTo(content.last().content, depth - 1, add)))

        private fun contentAt(content: List<TreeNode>, depth: Int): List<TreeNode> = (0 until depth).fold(content) { inner, _ -> inner[0].content }

        private fun closeNodeStart(node: TreeNode, openStart: Int, openEnd: Int): TreeNode {
            if (openStart <= 0) return node
            var content = node.content
            if (openStart > 1) content = content.replacing(0, closeNodeStart(content[0], openStart - 1, if (content.size == 1) openEnd - 1 else 0))
            content = ContentMatch(node.kind, false).fillBefore(content, false)!! + content
            if (openEnd <= 0) content = content + ContentMatch(node.kind, false).next(content)!!.fillBefore(emptyList(), true)!!
            return node.with(content)
        }

        private fun contentAfterFits(to: TreePos, depth: Int, kind: NodeKind, match: ContentMatch, open: Boolean): List<TreeNode>? {
            val node = to.node(depth)
            val index = if (open) to.indexAfter(depth) else to.index(depth)
            if (index == node.content.size && !kind.isLike(node.kind)) return null
            val rest = node.content.drop(index)
            // Code takes no marks and no hard breaks from other text.
            if (kind == NodeKind.CODE && node.kind != NodeKind.CODE && rest.any { text -> text.marks.any { it != 0 } }) return null
            return match.fillBefore(rest, true)
        }
    }
}
