package com.yidhan.core.editor

/**
 * Undo and redo. Android's own keeps plain strings, so it brings words back without their
 * marks and blocks.
 *
 * A step keeps the paragraphs it changed as they were, and how long they are now. It never
 * keeps the whole note. Undoing swaps the two, which makes the step for redo.
 */
internal class EditorHistory(private val buffer: EditorBuffer) {
    /** Whole paragraphs, without the last one's `\n`. [at] and [length] follow the text as it changes. */
    class Region(var at: Int, var length: Int, val before: EditorText) {
        fun holds(from: Int, to: Int) = at <= from && to <= at + length
    }

    private class Step(val selection: TextSelection, val regions: MutableList<Region>)

    private val undone = ArrayDeque<Step>()
    private val done = ArrayDeque<Step>()

    /** The kind of typing the last step holds, and where it ended. Null when the next letter starts a new step. */
    private var typing: Typing? = null

    private enum class Kind { TYPE, DELETE }
    private class Typing(val kind: Kind, val end: Int)

    val canUndo: Boolean get() = done.isNotEmpty()
    val canRedo: Boolean get() = undone.isNotEmpty()

    fun clear() {
        done.clear()
        undone.clear()
        typing = null
    }

    /** The paragraphs that [from] until [to] touches, before they change. */
    fun capture(from: Int, to: Int): Region {
        val start = buffer.paragraphStart(from)
        val end = buffer.contentEnd(to)
        return Region(start, end - start, buffer.slice(start, end))
    }

    /** Starts a step for one command. The caller changes [region]'s length if its text gets longer or shorter. */
    fun begin(selection: TextSelection, region: Region) {
        undone.clear()
        typing = null
        done.addLast(Step(selection, mutableListOf(region)))
        if (done.size > LIMIT) done.removeFirst()
    }

    /**
     * Records text that the keyboard already changed: at [at], [old] became [new]. [region] was
     * captured before. One step holds one typed word, one run of deletes, or one word the
     * keyboard replaced.
     */
    fun typed(selection: TextSelection, region: Region, at: Int, old: String, new: String, before: Char?) {
        // Typing over a selection is typing, however much it replaces.
        val kind = if (new.length >= old.length || new.isNotEmpty() && !selection.isCaret) Kind.TYPE else Kind.DELETE
        val last = typing?.takeIf { it.kind == kind }
        val continues = last != null && when {
            kind == Kind.DELETE -> at + old.length == last.end || at == last.end
            old.isEmpty() -> at == last.end && before?.isWhitespace() == false
            else -> at + old.length == last.end && new.startsWith(old)
        }
        val delta = new.length - old.length
        if (!continues || !extend(region, delta)) {
            region.length += delta
            begin(selection, region)
        }
        typing = Typing(kind, at + new.length)
    }

    /** Records [new] at [at], in the step that deleted the word it replaces. */
    fun corrected(selection: TextSelection, region: Region, at: Int, new: String) {
        if (!extend(region, new.length)) {
            region.length += new.length
            begin(selection, region)
        }
        typing = Typing(Kind.TYPE, at + new.length)
    }

    /** Lets the last step cover a change of [delta] characters in [region]. False when it does not reach there. */
    private fun extend(region: Region, delta: Int): Boolean {
        val step = done.lastOrNull() ?: return false
        val open = step.regions.firstOrNull { it.holds(region.at, region.at + region.length) } ?: return false
        undone.clear()
        open.length += delta
        step.regions.forEach { if (it.at > open.at) it.at += delta }
        return true
    }

    /** Adds [added] characters after the last paragraph to the step in progress. Call it before they are added. */
    fun extendAtEnd(added: Int) {
        val step = done.last()
        val end = buffer.text.length
        val last = buffer.paragraphStart(end)
        val region = step.regions.firstOrNull { it.holds(last, end) } ?: capture(end, end).also { step.regions += it }
        region.length += added
    }

    fun undo(selection: TextSelection): TextSelection? = move(done, undone, selection)
    fun redo(selection: TextSelection): TextSelection? = move(undone, done, selection)

    /** Puts a step's paragraphs back. Returns the selection from before the step. */
    private fun move(from: ArrayDeque<Step>, to: ArrayDeque<Step>, selection: TextSelection): TextSelection? {
        val step = from.removeLastOrNull() ?: return null
        typing = null
        val regions = step.regions.sortedBy { it.at }
        val back = regions.map { Region(it.at, it.before.text.length, buffer.slice(it.at, it.at + it.length)) }
        // From the end of the note, so the regions before keep their places.
        for (region in regions.asReversed()) restore(region)
        var moved = 0
        for ((index, region) in regions.withIndex()) {
            back[index].at += moved
            moved += region.before.text.length - region.length
        }
        to.addLast(Step(selection, back.toMutableList()))
        return step.selection
    }

    private fun restore(region: Region) {
        val content = region.before
        buffer.replace(region.at, region.at + region.length, content.text)
        buffer.setMarks(region.at, content.marks)
        var start = region.at
        for (block in content.blocks) {
            val end = buffer.paragraphEnd(start)
            buffer.setBlock(start, end, block)
            start = end
        }
    }

    private companion object {
        const val LIMIT = 100
    }
}
