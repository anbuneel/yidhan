package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel

/** What the next typed letter takes, for the toolbar. */
data class TypingState(val block: EditorBlock, val marks: Set<EditableMark>)

/**
 * The editor's rules, without Android. The rules are the web's (Tiptap and ProseMirror), as
 * the iPhone's EditorEngine.swift ports them.
 *
 * Typing arrives as a change somebody else made: a keyboard's composing text, autocorrect, a
 * spelling suggestion, a paste, a hardware key. The host calls [willChange] before it and
 * [didChange] after it. Android moves spans by itself during a change and gets it wrong for an
 * editor (K4-1, RESULTS.md), so the engine keeps what was there, compares the letters, and
 * writes the marks and blocks back. What Android did to them in between does not matter.
 *
 * Commands (a mark, a block, a hard break) go through a method here.
 */
class EditorEngine internal constructor(private val buffer: EditorBuffer) {
    private val history = EditorHistory(buffer)

    /** The marks the next letter typed at [Pending.at] takes: ProseMirror's stored marks. */
    private var pending: Pending? = null
    private var change: Change? = null

    /** The word a keyboard just deleted, while what it types next could be a correction of it. */
    private var deleted: Change? = null
    private var correcting = false

    /** The note was stored as nothing at all, not as an empty paragraph, and stays so while it is empty. */
    private var emptyIsNoBlocks = false

    private class Pending(val at: Int, val marks: Int)

    /** What was there before a change made outside the engine. */
    private class Change(
        val start: Int,
        val old: String,
        val oldMarks: IntArray,
        val firstBlock: EditorBlock,
        /** The block after each `\n` of [old] that ended a paragraph, by its place in [old]. */
        val blockAfter: Map<Int, EditorBlock>,
        /** The marks of the character before [start], or null at the start of a paragraph. */
        val marksBefore: Int?,
        val charBefore: Char?,
        val selection: TextSelection,
        val region: EditorHistory.Region,
        /** This is the second half of a correction, and [old] was deleted in the first half. */
        val corrects: Boolean = false,
    ) {
        fun correctedAt(region: EditorHistory.Region) =
            Change(start, old, oldMarks, firstBlock, blockAfter, marksBefore, charBefore, selection, region, corrects = true)

        fun endsParagraph(i: Int) = old[i] == '\n' && oldMarks[i] and MarkBits.BREAK == 0

        /** The marks of the character before place [i] of [old], or null at the start of a paragraph. */
        fun marksBefore(i: Int): Int? = when {
            i == 0 -> marksBefore
            endsParagraph(i - 1) -> null
            else -> oldMarks[i - 1].letters
        }

        /** The marks of the character after place [i] of [old], or null at the end of a paragraph. */
        fun marksAfter(i: Int): Int? = if (endsParagraph(i)) null else oldMarks[i].letters
    }

    internal fun load(document: EditableDocument) {
        history.clear()
        pending = null
        deleted = null
        emptyIsNoBlocks = document.blocks.isEmpty()
        buffer.show(EditorText.of(document))
    }

    /** The note as the text view holds it now, a word still being composed included. */
    internal val document: EditableDocument
        get() {
            val text = buffer.slice(0, buffer.text.length)
            val nothing = emptyIsNoBlocks && text.text.isEmpty() && text.blocks.single() == EditorBlock.Paragraph
            return if (nothing) EditableDocument(emptyList()) else text.document()
        }

    // Typing

    /** Before [count] characters at [at] are replaced by someone other than the engine. */
    fun willChange(at: Int, count: Int, selection: TextSelection) {
        val word = deleted?.takeIf { correcting && count == 0 && it.start == at }
        deleted = null
        correcting = false
        if (word != null) {
            change = word.correctedAt(history.capture(at, at))
            return
        }
        val old = buffer.text.substring(at, at + count)
        val start = buffer.paragraphStart(at)
        change = Change(
            start = at,
            old = old,
            oldMarks = buffer.marks(at, at + count),
            firstBlock = buffer.block(start),
            blockAfter = old.indices.filter { buffer.endsParagraph(at + it) }.associateWith { buffer.block(at + it + 1) },
            marksBefore = if (at == start) null else buffer.marks(at - 1, at)[0].letters,
            charBefore = if (at == 0) null else buffer.text[at - 1],
            selection = selection,
            region = history.capture(at, at + count),
        )
    }

    /**
     * The keyboard will now type what replaces the word it just deleted. Gboard corrects a word
     * this way on Android 15. The new letters take the old ones' marks, and undo brings the old
     * word back in one step.
     */
    fun correctDeleted() {
        correcting = deleted != null
    }

    /** After that change, which put [count] characters there. Returns false when it changed nothing. */
    fun didChange(count: Int): Boolean {
        val change = change ?: return false
        this.change = null
        val new = buffer.text.substring(change.start, change.start + count)
        val (prefix, suffix) = unchanged(change, new)
        val marks = newMarks(change, new, prefix, suffix)
        buffer.setMarks(change.start, marks)
        setBlocks(change, new, marks, prefix, suffix)
        // A keyboard often sends the word it already sent. That is no edit, and no undo step.
        if (new == change.old && !change.corrects) return false

        val at = change.start + prefix
        val inserted = new.substring(prefix, new.length - suffix)
        val removedEnd = change.old.length - suffix
        pending = when {
            inserted == "\n" -> marksKeptOnSplit(change, prefix, removedEnd)
            // A deleted selection leaves its first letter's marks to what is typed next.
            inserted.isEmpty() && !change.selection.isCaret && change.selection == TextSelection(at, change.start + removedEnd) ->
                change.marksAfter(prefix)?.let { Pending(at, it) }
            else -> null
        }
        if (change.corrects) history.corrected(change.selection, change.region, change.start, new)
        else history.typed(change.selection, change.region, change.start, change.old, new, change.charBefore)
        if (new.isEmpty() && change.selection.isCaret && change.blockAfter.isEmpty()) deleted = change
        addTrailingParagraph()
        return true
    }

    /**
     * How much of the start and the end of the changed text is the same as before. Where a new
     * letter repeats its neighbour, the letters alone do not say which one is new, so the caret
     * decides when it can: new letters go in at it, and Backspace takes the ones before it.
     */
    private fun unchanged(change: Change, new: String): Pair<Int, Int> {
        val old = change.old
        val most = minOf(old.length, new.length)
        var prefix = old.commonPrefixWith(new).length
        var suffix = old.commonSuffixWith(new).length.coerceAtMost(most - prefix)
        val caret = change.selection.start - change.start
        if (change.selection.isCaret && caret in 0..old.length && prefix + suffix == most) {
            val before = if (new.length >= old.length) caret else caret - (old.length - new.length)
            if (before >= 0 && new.startsWith(old.take(before)) && new.endsWith(old.takeLast(most - before))) {
                prefix = before
                suffix = most - before
            }
        }
        // Never cut an emoji in half: its two halves would get different marks.
        if (prefix > 0 && old[prefix - 1].isHighSurrogate()) prefix--
        if (suffix > 0 && old[old.length - suffix].isLowSurrogate()) suffix--
        return prefix to suffix
    }

    /** Letters that did not change keep their marks. New ones take the marks typed into. */
    private fun newMarks(change: Change, new: String, prefix: Int, suffix: Int): IntArray {
        val replacing = change.old.length > prefix + suffix
        val typed = pending?.takeIf { it.at == change.start + prefix }?.marks
            ?: if (replacing) change.marksAfter(prefix) ?: 0 else inherited(change, new, prefix)
        return IntArray(new.length) {
            when {
                it < prefix -> change.oldMarks[it]
                it >= new.length - suffix -> change.oldMarks[change.old.length - (new.length - it)]
                new[it] == '\n' -> 0
                else -> typed
            }
        }
    }

    /** The marks of the letter before; at the start of a paragraph, of the letter after. */
    private fun inherited(change: Change, new: String, prefix: Int): Int {
        change.marksBefore(prefix)?.let { return it }
        if (prefix < change.old.length) return change.marksAfter(prefix) ?: 0
        val next = change.start + new.length
        return if (next < buffer.text.length && !buffer.endsParagraph(next)) buffer.marks(next, next + 1)[0].letters else 0
    }

    /**
     * Return keeps bold and italic on for the new paragraph, as Tiptap's `splitBlock` does. At
     * the start of a paragraph it keeps nothing: the next letter takes the marks where it lands.
     */
    private fun marksKeptOnSplit(change: Change, prefix: Int, removedEnd: Int): Pending? {
        val at = change.start + prefix
        val kept = pending?.takeIf { it.at == at }?.marks
            ?: if (change.marksBefore(removedEnd) == null) return null
            else change.marksBefore(prefix) ?: change.marksAfter(prefix) ?: 0
        return Pending(at + 1, kept)
    }

    private fun setBlocks(change: Change, new: String, marks: IntArray, prefix: Int, suffix: Int) {
        var start = buffer.paragraphStart(change.start)
        var block = blockLeftByDelete(change, new) ?: change.firstBlock
        for (i in new.indices) {
            if (new[i] != '\n' || marks[i] and MarkBits.BREAK != 0) continue
            val next = change.start + i + 1
            buffer.setBlock(start, next, block)
            start = next
            block = when {
                i < prefix -> change.blockAfter[i] ?: block
                i >= new.length - suffix -> change.blockAfter[change.old.length - (new.length - i)] ?: block
                // Return at the end of a heading starts a paragraph.
                block is EditorBlock.Heading && buffer.contentEnd(next) == next -> EditorBlock.Paragraph
                else -> block
            }
        }
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
    }

    /**
     * What a delete across paragraphs leaves, as ProseMirror's `deleteRange` and `joinBackward`
     * leave it. Null when the first paragraph's block stays, which is the usual case.
     *
     * - The whole note: one plain paragraph.
     * - A paragraph deleted whole, into a later one that keeps some text: the later one's block.
     *   So Backspace after an empty paragraph keeps a heading a heading.
     */
    private fun blockLeftByDelete(change: Change, new: String): EditorBlock? {
        val last = change.blockAfter.maxByOrNull { it.key }?.value ?: return null
        val keepsNothing = new.isEmpty() && change.marksBefore == null
        return when {
            !keepsNothing -> null
            change.old == "\n" -> last
            buffer.text.isEmpty() -> EditorBlock.Paragraph
            else -> last.takeIf { buffer.contentEnd(change.start) > change.start }
        }
    }

    // Commands

    /** What the next letter typed at this selection takes. */
    fun typingState(selection: TextSelection): TypingState {
        val block = buffer.block(buffer.paragraphStart(selection.start))
        val marks = if (selection.isCaret) MarkBits.marks(typingMarks(selection.start))
        else EditableMark.entries.filterTo(mutableSetOf()) { rangeHasMark(it, selection) }
        return TypingState(block, marks)
    }

    private fun typingMarks(at: Int): Int {
        pending?.let { if (it.at == at) return it.marks }
        return when {
            at > 0 && !buffer.endsParagraph(at - 1) -> buffer.marks(at - 1, at)[0].letters
            at < buffer.text.length && !buffer.endsParagraph(at) -> buffer.marks(at, at + 1)[0].letters
            else -> 0
        }
    }

    /**
     * Whether a mark is on across the selection: some of it has the mark, and no letter lacks
     * it. A hard break counts only when it carries a mark, as in Tiptap's `isMarkActive`.
     */
    private fun rangeHasMark(mark: EditableMark, range: TextSelection): Boolean {
        val marks = buffer.marks(range.start, range.end)
        val counted = marks.indices.filter { buffer.text[range.start + it] != '\n' || marks[it].letters != 0 }
        return counted.isNotEmpty() && counted.all { marks[it] and MarkBits.of(mark) != 0 }
    }

    /**
     * Switches a mark on or off. With a caret it changes only what the next letter takes, and
     * the note not at all. Returns whether the note changed.
     */
    fun toggleMark(mark: EditableMark, selection: TextSelection): Boolean {
        val bit = MarkBits.of(mark)
        if (selection.isCaret) {
            pending = Pending(selection.start, typingMarks(selection.start) xor bit)
            return false
        }
        val range = wholeCharacters(selection)
        val on = !rangeHasMark(mark, range)
        val before = buffer.marks(range.start, range.end)
        val after = IntArray(before.size) {
            when {
                buffer.endsParagraph(range.start + it) -> 0
                on -> before[it] or bit
                else -> before[it] and bit.inv()
            }
        }
        if (after.contentEquals(before)) return false
        deleted = null
        history.begin(selection, history.capture(range.start, range.end))
        buffer.setMarks(range.start, after)
        pending = null
        addTrailingParagraph()
        return true
    }

    /** Widens a selection that cuts an emoji's two halves apart. */
    private fun wholeCharacters(selection: TextSelection): TextSelection {
        fun cuts(i: Int) = i > 0 && i < buffer.text.length && buffer.text[i].isLowSurrogate() && buffer.text[i - 1].isHighSurrogate()
        return TextSelection(
            if (cuts(selection.start)) selection.start - 1 else selection.start,
            if (cuts(selection.end)) selection.end + 1 else selection.end,
        )
    }

    /** Makes every paragraph the selection touches this block. Returns whether anything changed. */
    fun setBlock(block: EditorBlock, selection: TextSelection): Boolean {
        val starts = selectedParagraphs(selection)
        if (starts.all { buffer.block(it) == block }) return false
        deleted = null
        history.begin(selection, history.capture(starts.first(), starts.last()))
        for (start in starts) buffer.setBlock(start, buffer.paragraphEnd(start), block)
        addTrailingParagraph()
        return true
    }

    /** The heading buttons: a heading, or a paragraph when all of the selection already is that heading. */
    fun toggleHeading(level: HeadingLevel, selection: TextSelection): Boolean {
        val heading = EditorBlock.Heading(level)
        val on = selectedParagraphs(selection).all { buffer.block(it) == heading }
        return setBlock(if (on) EditorBlock.Paragraph else heading, selection)
    }

    /** A selection that ends just after a `\n` does not touch the paragraph that starts there. */
    private fun selectedParagraphs(selection: TextSelection): List<Int> {
        val starts = buffer.paragraphStarts(buffer.paragraphStart(selection.start), selection.end)
        return if (starts.size > 1 && starts.last() == selection.end) starts.dropLast(1) else starts
    }

    /**
     * A hard break in place of the selection. The break carries no mark, and the next letter
     * takes the marks from before it, as in Tiptap's `setHardBreak`. Returns the new caret.
     */
    fun insertHardBreak(selection: TextSelection): Int {
        val range = wholeCharacters(selection)
        val at = range.start
        val start = buffer.paragraphStart(at)
        val block = buffer.block(start)
        deleted = null
        val keepsMarks = pending?.at == at || buffer.paragraphStart(range.end) < range.end
        val marks = typingMarks(at)
        val region = history.capture(at, range.end)
        history.begin(selection, region)
        region.length += 1 - (range.end - at)
        buffer.replace(at, range.end, "\n")
        buffer.setMarks(at, intArrayOf(MarkBits.BREAK))
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
        addTrailingParagraph()
        pending = if (keepsMarks) Pending(at + 1, marks) else null
        return at + 1
    }

    /**
     * An empty paragraph after a heading at the end of the note, as Tiptap's TrailingNode adds.
     * Every save adds it too. Android draws an empty last line in the plain style, whatever its
     * block. Only after an edit, never when a note opens.
     */
    private fun addTrailingParagraph() {
        val end = buffer.text.length
        val last = buffer.paragraphStart(end)
        val block = buffer.block(last)
        if (block == EditorBlock.Paragraph) return
        history.extendAtEnd(1)
        buffer.replace(end, end, "\n")
        buffer.setMarks(end, intArrayOf(0))
        buffer.setBlock(last, end + 1, block)
        buffer.setBlock(end + 1, end + 1, EditorBlock.Paragraph)
    }

    /** Forgets a mark switched on, or a word deleted, at a caret that has moved away. */
    fun caretMoved(to: Int) {
        // During a change the caret moves before the letters are looked at.
        if (change != null) return
        if (pending?.at != to) pending = null
        if (deleted?.start != to) deleted = null
    }

    // Undo

    val canUndo: Boolean get() = history.canUndo
    val canRedo: Boolean get() = history.canRedo

    /** Takes the last step back. [selection] is the one now; returns the one to set, or null when there is no step. */
    fun undo(selection: TextSelection): TextSelection? = history.undo(selection).also { forget() }
    fun redo(selection: TextSelection): TextSelection? = history.redo(selection).also { forget() }

    private fun forget() {
        pending = null
        deleted = null
    }

    private companion object {
        /** The marks of a letter typed next to this character: a hard break passes on its marks, not that it is a break. */
        val Int.letters: Int get() = this and MarkBits.BREAK.inv()
    }
}
