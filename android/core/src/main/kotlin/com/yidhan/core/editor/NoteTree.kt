package com.yidhan.core.editor

import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteTextAlign

// A note as ProseMirror holds it: a tree of nodes, and positions that count each text unit as one, a rule
// as one, and the start and the end of every other node as one each. This file is the part of
// `prosemirror-model` the web's commands need, for the web's schema and nothing else. `TreeEdit` is
// `prosemirror-transform`, and `TreeCommands` the keys and buttons.
//
// The editor itself works on flat text ([EditorText]). It builds a tree only for what changes blocks.

/** What a node is, and what the web's schema (`RichTextEditor.tsx`) lets it hold. */
internal enum class NodeKind {
    DOC, PARAGRAPH, HEADING, CODE, RULE, QUOTE, BULLET, ORDERED, TASK, ITEM, TASK_ITEM, TEXT;

    val isTextblock get() = this == PARAGRAPH || this == HEADING || this == CODE
    val isList get() = this == BULLET || this == ORDERED || this == TASK
    val isItem get() = this == ITEM || this == TASK_ITEM
    val isLeaf get() = this == RULE || this == TEXT
    val isBlock get() = this != DOC && this != TEXT && !isItem

    /** `defining` in the schema: a paste into an empty one, or of a whole one, keeps it. */
    val isDefining get() = this == HEADING || this == CODE || this == QUOTE || isItem

    /** What a list of this kind holds. */
    val item get() = if (this == TASK) TASK_ITEM else ITEM

    /** The kind of a list. */
    val list get() = ListKind.entries[ordinal - BULLET.ordinal]

    /** ProseMirror's `compatibleContent`: the two can hold at least one same thing first. */
    fun isLike(other: NodeKind): Boolean {
        if (this == other) return true
        fun first(kind: NodeKind) = when {
            kind.isTextblock -> setOf(TEXT)
            kind.isList -> setOf(kind.item)
            kind.isItem -> setOf(PARAGRAPH)
            kind == DOC || kind == QUOTE -> setOf(PARAGRAPH, QUOTE)
            else -> emptySet()
        }
        return first(this).any { it in first(other) }
    }

    companion object {
        fun of(list: ListKind) = entries[BULLET.ordinal + list.ordinal]
    }
}

/** How far into its content a node is (ProseMirror's `ContentMatch`). All that matters here is whether there is any before this. */
internal data class ContentMatch(val kind: NodeKind, val hasStarted: Boolean) {
    /** Whether the content may end here. */
    val isValidEnd get() = hasStarted || kind.isTextblock || kind.isLeaf

    fun next(child: NodeKind): ContentMatch? {
        val fits = when {
            kind.isTextblock -> child == NodeKind.TEXT
            kind.isList -> child == kind.item
            kind.isItem && !hasStarted -> child == NodeKind.PARAGRAPH
            kind.isLeaf -> false
            else -> child.isBlock
        }
        return if (fits) ContentMatch(kind, true) else null
    }

    fun next(children: List<TreeNode>): ContentMatch? = children.fold(this as ContentMatch?) { match, child -> match?.next(child.kind) }

    /** The empty nodes to put here so that [children] fit after them, or null when none make them fit. */
    fun fillBefore(children: List<TreeNode>, toEnd: Boolean): List<TreeNode>? {
        fun ContentMatch.takesAll() = next(children)?.let { !toEnd || it.isValidEnd } == true
        if (takesAll()) return emptyList()
        if (hasStarted || kind.isTextblock || kind.isLeaf) return null
        val fill = if (kind.isList) TreeNode(kind.item, listOf(EMPTY_PARAGRAPH)) else EMPTY_PARAGRAPH
        return if (copy(hasStarted = true).takesAll()) listOf(fill) else null
    }

    /** The nodes to put around a [target] so that it fits here, outermost first, or null. */
    fun wrappingFor(target: NodeKind): List<NodeKind>? = when {
        next(target) != null -> emptyList()
        kind.isTextblock || kind.isLeaf -> null
        kind.isList -> ContentMatch(kind.item, false).wrappingFor(target)?.let { listOf(kind.item) + it }
        target == NodeKind.TEXT -> listOf(NodeKind.PARAGRAPH)
        kind.isItem && !hasStarted -> null
        target == NodeKind.ITEM -> listOf(NodeKind.BULLET)
        target == NodeKind.TASK_ITEM -> listOf(NodeKind.TASK)
        else -> null
    }
}

private val NO_MARKS = IntArray(0)
internal val EMPTY_PARAGRAPH = TreeNode(NodeKind.PARAGRAPH)

/**
 * One node. It never changes. [number] tells two quotes or lists that touch apart, and means nothing to a
 * command: a node split in two leaves two with one number, and [EditorText] gives the second a new one.
 * A text node has [text], with a mask of [MarkBits] for each character. A text block has one at most.
 */
internal class TreeNode(
    val kind: NodeKind,
    val content: List<TreeNode> = emptyList(),
    val number: Int = 0,
    val checked: Boolean = false,
    val align: NoteTextAlign? = null,
    val level: HeadingLevel? = null,
    val text: String = "",
    val marks: IntArray = NO_MARKS,
) {
    val contentSize: Int = content.sumOf { it.width }
    /** ProseMirror's `nodeSize`. */
    val width: Int get() = if (kind == NodeKind.TEXT) text.length else if (kind == NodeKind.RULE) 1 else contentSize + 2

    fun with(content: List<TreeNode>) = TreeNode(kind, content.joined(kind), number, checked, align, level)

    /** The same content in a node of another kind. A block without `align` in the schema loses it. */
    fun become(kind: NodeKind, level: HeadingLevel? = null, align: NoteTextAlign? = null, checked: Boolean = false) =
        TreeNode(kind, content.joined(kind), number, checked, align.takeIf { kind == NodeKind.PARAGRAPH || kind == NodeKind.HEADING }, level)

    /** For another note, or the same one again: the quotes and lists get new numbers there. */
    fun withoutNumbers(): TreeNode = if (kind.isTextblock || kind.isLeaf) this else TreeNode(kind, content.map(TreeNode::withoutNumbers), checked = checked)

    fun isSameAs(other: TreeNode) = kind == other.kind && checked == other.checked && align == other.align && level == other.level

    fun matchAt(index: Int) = ContentMatch(kind, index > 0)

    /** Whether [with] can take the place of the children from [from] until [to]. */
    fun canReplace(from: Int, to: Int, with: List<TreeNode> = emptyList()): Boolean =
        matchAt(from).next(with)?.next(content.subList(to, content.size))?.isValidEnd == true

    fun canReplaceWith(from: Int, to: Int, kind: NodeKind): Boolean =
        matchAt(from).next(kind)?.next(content.subList(to, content.size))?.isValidEnd == true

    /** Whether this kind of node can hold exactly [children]. */
    fun accepts(children: List<TreeNode>) = matchAt(0).next(children)?.isValidEnd == true

    fun cut(from: Int, to: Int): TreeNode = when {
        kind == NodeKind.TEXT -> text(text.substring(from, to), marks.copyOfRange(from, to))
        from == 0 && to == contentSize -> this
        else -> with(content.cut(from, to))
    }

    /** Goes over this node's descendants that [from] until [to] touches, the outer ones first. [visit] says whether to go on into one. */
    fun between(from: Int, to: Int, start: Int = 0, visit: (node: TreeNode, pos: Int, parent: TreeNode, index: Int) -> Boolean) {
        var pos = 0
        for ((i, child) in content.withIndex()) {
            val end = pos + child.width
            if (pos >= to) break
            if (end > from && visit(child, start + pos, this, i) && child.content.isNotEmpty()) {
                child.between(maxOf(0, from - pos - 1), minOf(child.contentSize, to - pos - 1), start + pos + 1, visit)
            }
            pos = end
        }
    }

    /** Where the content of each text block starts, and each rule, in order. */
    fun leaves(): List<Int> = buildList {
        between(0, contentSize) { node, pos, _, _ ->
            if (node.kind.isTextblock) add(pos + 1) else if (node.kind == NodeKind.RULE) add(pos)
            !node.kind.isTextblock
        }
    }

    companion object {
        fun text(text: String, marks: IntArray) = TreeNode(NodeKind.TEXT, text = text, marks = marks)
    }
}

internal val List<TreeNode>.width: Int get() = sumOf { it.width }

/** Neighbouring texts as one, as [kind] holds them: code has no marks, and its line ends are its own. */
private fun List<TreeNode>.joined(kind: NodeKind): List<TreeNode> {
    if (!kind.isTextblock) return this
    val texts = filter { it.text.isNotEmpty() }
    if (texts.isEmpty()) return emptyList()
    val isCode = kind == NodeKind.CODE
    if (texts.size == 1 && (!isCode || texts[0].marks.all { it and MarkBits.BREAK.inv() == 0 })) return texts
    val marks = IntArray(texts.sumOf { it.text.length })
    var at = 0
    for (node in texts) for (mask in node.marks) marks[at++] = if (isCode) mask and MarkBits.BREAK else mask
    return listOf(TreeNode.text(texts.joinToString("") { it.text }, marks))
}

/** The part of some nodes between two positions. A node cut through keeps its kind. */
internal fun List<TreeNode>.cut(from: Int, to: Int): List<TreeNode> = buildList {
    var pos = 0
    for (child in this@cut) {
        val end = pos + child.width
        if (end > from && pos < to) {
            add(
                when {
                    pos >= from && end <= to -> child
                    child.kind == NodeKind.TEXT -> child.cut(maxOf(0, from - pos), minOf(child.text.length, to - pos))
                    else -> child.cut(maxOf(0, from - pos - 1), minOf(child.contentSize, to - pos - 1))
                },
            )
        }
        pos = end
    }
}

internal fun List<TreeNode>.replacing(index: Int, node: TreeNode): List<TreeNode> = toMutableList().also { it[index] = node }

/** The child a position is in or before, and where that child starts. */
private fun List<TreeNode>.childAt(pos: Int): Pair<Int, Int> {
    var start = 0
    forEachIndexed { i, child ->
        if (start + child.width > pos) return i to start
        start += child.width
    }
    return size to start
}

/** A position in a tree, with the nodes around it (ProseMirror's `ResolvedPos`). Depth 0 is the note. */
internal class TreePos private constructor(val pos: Int, private val nodes: List<TreeNode>, private val indexes: List<Int>, private val offsets: List<Int>) {
    val depth: Int get() = nodes.lastIndex
    val parent: TreeNode get() = nodes.last()
    val parentOffset: Int get() = pos - start()

    /** How far into a text node it is, or 0 between two nodes. */
    private val textOffset: Int get() = pos - offsets.last()

    fun node(depth: Int = this.depth): TreeNode = nodes[depth]
    fun index(depth: Int = this.depth): Int = indexes[depth]
    fun indexAfter(depth: Int = this.depth): Int = if (depth == this.depth && textOffset == 0) index(depth) else index(depth) + 1
    fun start(depth: Int = this.depth): Int = if (depth == 0) 0 else offsets[depth - 1] + 1
    fun end(depth: Int = this.depth): Int = start(depth) + node(depth).contentSize
    fun before(depth: Int = this.depth): Int = if (depth == this.depth + 1) pos else offsets[depth - 1]
    fun after(depth: Int = this.depth): Int = if (depth == this.depth + 1) pos else offsets[depth - 1] + node(depth).width

    val nodeBefore: TreeNode?
        get() = when {
            textOffset > 0 -> parent.content[index()].cut(0, textOffset)
            index() == 0 -> null
            else -> parent.content[index() - 1]
        }
    val nodeAfter: TreeNode?
        get() = parent.content.getOrNull(index())?.let { if (textOffset > 0) it.cut(textOffset, it.text.length) else it }
    val isInText: Boolean get() = textOffset > 0

    fun sharedDepth(other: Int): Int = (depth downTo 1).firstOrNull { start(it) <= other && end(it) >= other } ?: 0

    /** The children of the deepest node around both positions that they touch. [accepts] can ask for a node further out. */
    fun rangeTo(other: TreePos, accepts: (TreeNode) -> Boolean = { true }): TreeRange? {
        if (other.pos < pos) return other.rangeTo(this, accepts)
        val from = depth - if (parent.kind.isTextblock || pos == other.pos) 1 else 0
        return (from downTo 0).firstOrNull { other.pos <= end(it) && accepts(node(it)) }?.let { TreeRange(this, other, it) }
    }

    companion object {
        fun of(doc: TreeNode, pos: Int): TreePos {
            if (pos < 0 || pos > doc.contentSize) throw TreeRefusal("no position $pos")
            val nodes = mutableListOf<TreeNode>()
            val indexes = mutableListOf<Int>()
            val offsets = mutableListOf<Int>()
            var node = doc
            var start = 0
            var inParent = pos
            while (true) {
                val (index, offset) = node.content.childAt(inParent)
                nodes += node
                indexes += index
                offsets += start + offset
                val rest = inParent - offset
                if (rest == 0) break
                node = node.content[index]
                if (node.kind == NodeKind.TEXT) break
                inParent = rest - 1
                start += offset + 1
            }
            return TreePos(pos, nodes, indexes, offsets)
        }
    }
}

/** Some neighbouring children of one node: those [from] and [to] are in, at [depth]. */
internal class TreeRange(val from: TreePos, val to: TreePos, val depth: Int) {
    val start get() = from.before(depth + 1)
    val end get() = to.after(depth + 1)
    val parent get() = from.node(depth)
    val startIndex get() = from.index(depth)
    val endIndex get() = to.indexAfter(depth)
}

/** A piece of a tree. The first [openStart] nodes on its left edge, and [openEnd] on its right, are cut through. */
internal class TreeSlice(val content: List<TreeNode>, val openStart: Int, val openEnd: Int) {
    val width: Int get() = content.width - openStart - openEnd

    /** With [insert] put in, or null when it does not fit there. */
    fun withInserted(at: Int, insert: List<TreeNode>): TreeSlice? =
        inserted(content, at + openStart, insert, null)?.let { TreeSlice(it, openStart, openEnd) }

    private fun inserted(content: List<TreeNode>, at: Int, insert: List<TreeNode>, parent: TreeNode?): List<TreeNode>? {
        val (index, offset) = content.childAt(at)
        val child = content.getOrNull(index)
        if (offset == at || child?.kind == NodeKind.TEXT) {
            if (parent != null && !parent.canReplace(index, index, insert)) return null
            return content.cut(0, at) + insert + content.cut(at, content.width)
        }
        val inner = inserted(child!!.content, at - offset - 1, insert, child) ?: return null
        return content.replacing(index, child.with(inner))
    }

    companion object {
        val EMPTY = TreeSlice(emptyList(), 0, 0)

        /** Open as far as it goes on both sides, as a paste is. */
        fun open(content: List<TreeNode>): TreeSlice {
            fun depth(next: (List<TreeNode>) -> TreeNode?): Int =
                generateSequence(next(content)) { next(it.content) }.takeWhile { !it.kind.isLeaf }.count()
            return TreeSlice(content, depth { it.firstOrNull() }, depth { it.lastOrNull() })
        }
    }
}

/** A change the schema does not allow, which ProseMirror throws too. The note stays as it is. Never leaves the package. */
internal class TreeRefusal(message: String) : Exception(message)

/** Puts [slice] in place of what is between two positions (ProseMirror's `replace`). It joins what is open, and throws when the result is not valid. */
internal fun TreeNode.replaced(from: Int, to: Int, slice: TreeSlice): TreeNode {
    val left = TreePos.of(this, from)
    val right = TreePos.of(this, to)
    if (slice.openStart > left.depth || left.depth - slice.openStart != right.depth - slice.openEnd) throw TreeRefusal("open depths differ")
    return replaceOuter(left, right, slice, 0)
}

internal fun TreeNode.slice(from: Int, to: Int): TreeSlice {
    if (from == to) return TreeSlice.EMPTY
    val left = TreePos.of(this, from)
    val right = TreePos.of(this, to)
    val depth = left.sharedDepth(to)
    val start = left.start(depth)
    return TreeSlice(left.node(depth).content.cut(from - start, to - start), left.depth - depth, right.depth - depth)
}

private fun replaceOuter(from: TreePos, to: TreePos, slice: TreeSlice, depth: Int): TreeNode {
    val index = from.index(depth)
    val node = from.node(depth)
    if (index == to.index(depth) && depth < from.depth - slice.openStart) {
        return node.with(node.content.replacing(index, replaceOuter(from, to, slice, depth + 1)))
    }
    if (slice.content.isEmpty()) return node.closed(replaceTwoWay(from, to, depth))
    if (slice.openStart == 0 && slice.openEnd == 0 && from.depth == depth && to.depth == depth) {
        return node.closed(node.content.cut(0, from.parentOffset) + slice.content + node.content.cut(to.parentOffset, node.contentSize))
    }
    // The slice in copies of the nodes around the place it goes, so that both sides are equally deep.
    val extra = from.depth - slice.openStart
    val around = (extra - 1 downTo 0).fold(from.node(extra).with(slice.content)) { inner, level -> from.node(level).with(listOf(inner)) }
    val start = TreePos.of(around, slice.openStart + extra)
    val end = TreePos.of(around, around.contentSize - slice.openEnd - extra)
    return node.closed(replaceThreeWay(from, start, end, to, depth))
}

private fun TreeNode.closed(content: List<TreeNode>): TreeNode = with(content).also { if (!it.accepts(it.content)) throw TreeRefusal("content does not fit $kind") }

/** The node both are in at this depth, when what is in the second can go on in the first. */
private fun joinable(before: TreePos, after: TreePos, depth: Int): TreeNode {
    val node = before.node(depth)
    checkJoins(node, after.node(depth))
    return node
}

private fun checkJoins(node: TreeNode, after: TreeNode) {
    if (!after.kind.isLike(node.kind)) throw TreeRefusal("${after.kind} does not join ${node.kind}")
}

private fun MutableList<TreeNode>.addRange(start: TreePos?, end: TreePos?, depth: Int) {
    val node = (end ?: start)!!.node(depth)
    var first = 0
    val last = end?.index(depth) ?: node.content.size
    if (start != null) {
        first = start.index(depth)
        if (start.depth > depth) first++
        else if (start.isInText) {
            add(start.nodeAfter!!)
            first++
        }
    }
    for (i in first until last) add(node.content[i])
    if (end != null && end.depth == depth && end.isInText) add(end.nodeBefore!!)
}

private fun replaceTwoWay(from: TreePos, to: TreePos, depth: Int): List<TreeNode> = buildList {
    addRange(null, from, depth)
    if (from.depth > depth) add(joinable(from, to, depth + 1).closed(replaceTwoWay(from, to, depth + 1)))
    addRange(to, null, depth)
}

private fun replaceThreeWay(from: TreePos, start: TreePos, end: TreePos, to: TreePos, depth: Int): List<TreeNode> = buildList {
    val openStart = if (from.depth > depth) joinable(from, start, depth + 1) else null
    val openEnd = if (to.depth > depth) joinable(end, to, depth + 1) else null
    addRange(null, from, depth)
    if (openStart != null && openEnd != null && start.index(depth) == end.index(depth)) {
        checkJoins(openStart, openEnd)
        add(openStart.closed(replaceThreeWay(from, start, end, to, depth + 1)))
    } else {
        if (openStart != null) add(openStart.closed(replaceTwoWay(from, start, depth + 1)))
        addRange(start, end, depth)
        if (openEnd != null) add(openEnd.closed(replaceTwoWay(end, to, depth + 1)))
    }
    addRange(to, null, depth)
}
