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
        val open = done.lastOrNull()?.regions?.firstOrNull { it.holds(region.at, region.at + region.length) } ?: return false
        undone.clear()
        resize(open, delta)
        return true
    }

    /**
     * Makes the last step hold the paragraphs that [from] until [to] touches, in one region. Call
     * it before they change, then [resize] if their text gets longer or shorter.
     */
    fun cover(from: Int, to: Int): Region {
        val regions = done.last().regions
        val start = buffer.paragraphStart(from)
        val end = buffer.contentEnd(to)
        regions.firstOrNull { it.holds(start, end) }?.let { return it }
        val touched = regions.filter { it.at <= end && it.at + it.length >= start }.sortedBy { it.at }
        if (touched.isEmpty()) return capture(start, end).also { regions += it }

        // Between the regions the text is still as it was before the step.
        val at = minOf(start, touched.first().at)
        val until = maxOf(end, touched.last().run { this.at + length })
        val text = StringBuilder()
        val marks = mutableListOf<Int>()
        val blocks = mutableListOf<EditorBlock>()
        fun unchanged(pieceStart: Int, pieceEnd: Int, next: Region?) {
            if (pieceStart == pieceEnd && (next != null || blocks.isNotEmpty())) return
            text.append(buffer.text, pieceStart, pieceEnd)
            marks += buffer.marks(pieceStart, pieceEnd).toList()
            if (blocks.isEmpty()) blocks += buffer.block(pieceStart)
            for (i in pieceStart until pieceEnd) if (buffer.endsParagraph(i) && i + 1 != next?.at) blocks += buffer.block(i + 1)
        }
        var done = at
        for (region in touched) {
            unchanged(done, region.at, region)
            text.append(region.before.text)
            marks += region.before.marks.toList()
            blocks += region.before.blocks
            done = region.at + region.length
        }
        unchanged(done, until, null)
        regions -= touched.toSet()
        return Region(at, until - at, EditorText(text.toString(), marks.toIntArray(), blocks, buffer.links)).also { regions += it }
    }

    /** The text of [region], from the last step, got [delta] characters longer. */
    fun resize(region: Region, delta: Int) {
        region.length += delta
        done.last().regions.forEach { if (it.at > region.at) it.at += delta }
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
