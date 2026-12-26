package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.LinkHref
import com.yidhan.core.notehtml.ListKind

/** What the next typed letter takes, for the toolbar. */
data class TypingState(val block: EditorBlock, val marks: Set<EditableMark>, val link: String? = null)

/** What a key did, for the host. */
enum class KeyResult {
    /** An ordinary edit. The host makes it, as typing. */
    ORDINARY,

    /** The engine changed the note. The caret stays. */
    EDITED,

    /** The note did not change, and the caret goes to the start of the next paragraph. */
    NEXT_PARAGRAPH,
}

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
 * Commands (a mark, a block, a list, a hard break) and a paste go through a method here. So do
 * Backspace and Delete with a caret, first: at the edge of a list they are not a plain delete.
 */
class EditorEngine internal constructor(private val buffer: EditorBuffer) {
    private val history = EditorHistory(buffer)
    private val lists = EditorLists(buffer, history)
    private val links = EditorLinks(buffer)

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
        val text = EditorText.of(document, buffer.links)
        lists.load(text.blocks)
        buffer.show(text)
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
        if (new == "\n" && change.firstBlock is EditorBlock.Item && change.selection.isCaret && change.region.before.text.isEmpty() &&
            !holdsList(change.firstBlock, buffer.nextParagraph(change.start + 1))
        ) {
            leaveList(change)
            return true
        }
        val (prefix, suffix) = unchanged(change, new)
        val marks = newMarks(change, new, prefix, suffix)
        buffer.setMarks(change.start, marks)
        val left = leftByDelete(change, new)
        setBlocks(change, new, marks, prefix, suffix, left)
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
        // In the step just recorded, so one undo takes the word and its link back.
        links.afterInsert(at, at + inserted.length)
        if (change.blockAfter.isNotEmpty()) settleLists(change, new, left)
        addTrailingParagraph()
        return true
    }

    private fun holdsList(item: EditorBlock.Item, next: Int?): Boolean {
        val path = (next?.let(buffer::block) as? EditorBlock.Item)?.path ?: return false
        return path.size > item.path.size && path.isIn(item.path)
    }

    /** Return in an empty item: the `\n` goes again, and the item goes one level out. */
    private fun leaveList(change: Change) {
        buffer.replace(change.start, change.start + 1, "")
        buffer.setBlock(change.start, buffer.paragraphEnd(change.start), change.firstBlock)
        history.begin(change.selection, change.region)
        // Tiptap makes a new item where a nested one lands, so its box is not ticked.
        lists.change(change.start) {
            lift(it.toList())
            untick(it.first)
        }
        pending = null
    }

    /** What a delete across paragraphs does to lists, once the text it joined has its block. */
    private fun settleLists(change: Change, new: String, left: Left?) {
        if (left == Left.NOTHING) removeEmptyParagraph(change.start)
        // The last paragraph may be the one that went.
        fun paragraph(at: Int) = buffer.paragraphStart(minOf(at, buffer.text.length))
        lists.change(paragraph(change.start), paragraph(change.start + new.length)) {
            if (left == null) followOn(change.blockAfter.maxBy { entry -> entry.key }.value, it.last)
        }
    }

    /** From one list into another: what followed the item [old] in its lists goes on in those of the one at [at]. */
    private fun ListTree.followOn(old: EditorBlock, at: Int) {
        if (old is EditorBlock.Item) path(at)?.let { continueLists(at + 1, old.path, it) }
    }

    /** Removes the empty paragraph at [start] with one `\n`: the one after it, or the one before the last paragraph. */
    private fun removeEmptyParagraph(start: Int) {
        val next = buffer.nextParagraph(start)
        val kept = next ?: buffer.previousParagraph(start) ?: return
        val block = buffer.block(kept)
        val first = minOf(start, kept)
        val at = maxOf(start, kept) - 1
        val region = history.cover(first, maxOf(start, kept))
        buffer.replace(at, at + 1, "")
        history.resize(region, -1)
        buffer.setBlock(first, buffer.paragraphEnd(first), block)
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
     * Return keeps the marks on for the new paragraph, but not a link, as Tiptap's `splitBlock` does. At
     * the start of a paragraph it keeps nothing: the next letter takes the marks where it lands.
     */
    private fun marksKeptOnSplit(change: Change, prefix: Int, removedEnd: Int): Pending? {
        val at = change.start + prefix
        val kept = pending?.takeIf { it.at == at }?.marks
            ?: if (change.marksBefore(removedEnd) == null) return null
            else change.marksBefore(prefix) ?: change.marksAfter(prefix) ?: 0
        return Pending(at + 1, kept and MarkBits.LINK.inv())
    }

    /**
     * A tick stays with the words that were there: Return makes a new item with an empty box after
     * them, or before them when the caret was at their start (Tiptap's `splitListItem`).
     */
    private fun setBlocks(change: Change, new: String, marks: IntArray, prefix: Int, suffix: Int, left: Left?) {
        var start = buffer.paragraphStart(change.start)
        var block = when (left) {
            Left.PLAIN -> EditorBlock.Paragraph
            Left.LAST -> change.blockAfter.maxBy { it.key }.value
            Left.NOTHING, null -> change.firstBlock
        }
        for (i in new.indices) {
            if (new[i] != '\n' || marks[i] and MarkBits.BREAK != 0) continue
            val next = change.start + i + 1
            val item = block as? EditorBlock.Item
            val isTyped = i >= prefix && i < new.length - suffix
            val opens = isTyped && next - 1 == start
            buffer.setBlock(start, next, if (opens && item != null) item.unchecked else block)
            start = next
            block = when {
                item != null && isTyped -> if (opens) item else item.unchecked
                i < prefix -> change.blockAfter[i] ?: block
                i >= new.length - suffix -> change.blockAfter[change.old.length - (new.length - i)] ?: block
                // Return at the end of a heading starts a paragraph.
                block is EditorBlock.Heading && buffer.contentEnd(next) == next -> EditorBlock.Paragraph
                else -> block
            }
        }
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
    }

    /** What a delete across paragraphs leaves, when it is not the first paragraph's block. */
    private enum class Left {
        /** The whole note went: one plain paragraph. */
        PLAIN,

        /** The first paragraph went whole. The last one keeps its block, and what is left of its text. */
        LAST,

        /** A whole list went, or a whole item with what is nested in it. No empty item stays behind. */
        NOTHING,
    }

    /**
     * What a delete across paragraphs leaves, as ProseMirror's `deleteRange` and `joinBackward`
     * leave it. Null when the first paragraph's block stays, which is the usual case.
     *
     * - A paragraph deleted whole, into a later one that keeps some text, leaves the later one's
     *   block. So Backspace after an empty paragraph keeps a heading a heading. A list counts as
     *   one block here: only its first item starts it, and only its last paragraph ends it.
     * - An empty item is not deleted by a caret: what is joined to it goes into it.
     */
    private fun leftByDelete(change: Change, new: String): Left? {
        if (change.blockAfter.isEmpty() || new.isNotEmpty() || change.marksBefore != null) return null
        val isItem = change.firstBlock is EditorBlock.Item
        if (isItem && change.selection.isCaret) return null
        if (!isItem && change.old == "\n") return Left.LAST
        if (buffer.text.isEmpty()) return Left.PLAIN

        // The lists as they were before the delete.
        val around = lists.Around(change.start, change.start)
        val first = around.first
        val last = first + change.blockAfter.size
        val blocks = around.tree.blocks.toMutableList().apply {
            this[first] = change.firstBlock
            addAll(first + 1, change.blockAfter.toSortedMap().values)
        }
        val tree = ListTree(blocks) { error("nothing changes here") }
        val endsParagraph = buffer.contentEnd(change.start) == change.start
        val startsList = tree.listStart(first) == first
        return when {
            isItem && endsParagraph && (tree.subtreeEnd(first) == last || startsList && tree.listEnd(first) == last) -> Left.NOTHING
            startsList && !(isItem && tree.path(first) == tree.path(last)) && !(endsParagraph && tree.listEnd(last) == last) -> Left.LAST
            else -> null
        }
    }

    /**
     * Backspace, before the host deletes anything. At the start of an item the item leaves its
     * list one level out, at the start of the note too, where a keyboard has nothing to delete. A
     * bullet or a number that leaves its list right after a checklist also joins the item before it:
     * Tiptap runs its Backspace for the one item type and then for the other. The caret stays with
     * the words.
     */
    fun backspace(selection: TextSelection): KeyResult {
        val at = selection.start
        if (!selection.isCaret || buffer.paragraphStart(at) != at) return KeyResult.ORDINARY
        val item = buffer.block(at) as? EditorBlock.Item ?: return KeyResult.ORDINARY
        val before = buffer.previousParagraph(at)
        val afterChecklist = item.path.size == 1 && item.kind != ListKind.TASK &&
            (before?.let(buffer::block) as? EditorBlock.Item)?.path?.first()?.isTask == true
        command(selection, at..at) {
            lists.change(at) { lift(it.toList()) }
            if (afterChecklist) joinTo(before, at)
        }
        return KeyResult.EDITED
    }

    /** The paragraph at [start] goes on in the one right before it, at [before], which keeps its block. */
    private fun joinTo(before: Int, start: Int) {
        val block = buffer.block(before)
        val region = history.cover(before, start)
        buffer.replace(start - 1, start, "")
        history.resize(region, -1)
        buffer.setBlock(before, buffer.paragraphEnd(before), block)
    }

    /** Delete, the key that takes what is after the caret, before the host deletes anything. */
    fun deleteForward(selection: TextSelection): KeyResult {
        val at = selection.start
        if (!selection.isCaret || buffer.contentEnd(at) != at) return KeyResult.ORDINARY
        val next = buffer.nextParagraph(at) ?: return KeyResult.ORDINARY
        val start = buffer.paragraphStart(at)
        val block = buffer.block(start)
        val after = buffer.block(next)
        return when {
            // The paragraph after a list joins it as an item. An empty item only lets the caret out.
            // After a nested item, the text joins that item.
            block is EditorBlock.Item && block.path.size == 1 && after == EditorBlock.Paragraph -> {
                if (start == at) return KeyResult.NEXT_PARAGRAPH
                command(selection, next..next) {
                    lists.change(next) {
                        blocks[it.first] = block.unchecked
                        join(it.first)
                    }
                }
                KeyResult.EDITED
            }
            // The first item after a paragraph leaves its list. The second Delete joins the two. The same
            // from a checklist into a bullet list or back: their items never join. An empty item only
            // lets the caret out.
            after is EditorBlock.Item && (block !is EditorBlock.Item && start < at || isOtherTopList(block, after)) -> {
                if (start == at) return KeyResult.NEXT_PARAGRAPH
                command(selection, next..next) { lists.change(next) { lift(it.toList()) } }
                KeyResult.EDITED
            }
            else -> KeyResult.ORDINARY
        }
    }

    private fun isOtherTopList(block: EditorBlock, after: EditorBlock.Item) = block is EditorBlock.Item &&
        block.path.size == 1 && after.path.size == 1 && block.path[0].isTask != after.path[0].isTask

    // Commands

    /** Runs a command that changes whole paragraphs of [range] and what touches them, as one undo step. */
    private inline fun command(selection: TextSelection, range: IntRange, change: () -> Unit) {
        deleted = null
        pending = null
        history.begin(selection, history.capture(range.first, range.last))
        change()
        addTrailingParagraph()
    }

    /** What the next letter typed at this selection takes. */
    fun typingState(selection: TextSelection): TypingState {
        val block = buffer.block(buffer.paragraphStart(selection.start))
        if (selection.isCaret) return typingMarks(selection.start).let { TypingState(block, MarkBits.marks(it), buffer.links.href(it)) }
        return TypingState(block, MarkBits.marks(marksOn(selection)), links.activeIn(selection))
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
     * The marks that are on across the selection: some of it has the mark, and no letter lacks it. A
     * hard break counts only when it carries a mark, and code, which can hold no other mark, never
     * counts against one, as in Tiptap's `isMarkActive`.
     */
    private fun marksOn(range: TextSelection): Int {
        var some = 0
        var every = -1
        buffer.marks(range.start, range.end).forEachIndexed { i, marks ->
            if (buffer.text[range.start + i] == '\n' && marks.letters == 0) return@forEachIndexed
            some = some or marks
            if (marks and CODE == 0) every = every and marks
        }
        return some and every
    }

    /**
     * Switches a mark on or off. With a caret it changes only what the next letter takes, and
     * the note not at all. Code takes the place of every other mark, and nothing goes on code
     * ([MarkBits.add]). Returns whether the note changed.
     */
    fun toggleMark(mark: EditableMark, selection: TextSelection): Boolean {
        val bit = MarkBits.of(mark)
        if (selection.isCaret) {
            val marks = typingMarks(selection.start)
            pending = Pending(selection.start, if (marks and bit != 0) marks and bit.inv() else MarkBits.add(marks, bit))
            return false
        }
        val range = wholeCharacters(selection)
        val on = marksOn(range) and bit == 0
        return changeMarks(range, selection) { if (on) MarkBits.add(it, bit) else it and bit.inv() }
    }

    /** Gives each letter and hard break of [range] other marks, as one undo step. Returns whether any changed. */
    private inline fun changeMarks(range: TextSelection, selection: TextSelection, change: (Int) -> Int): Boolean {
        val before = buffer.marks(range.start, range.end)
        val after = IntArray(before.size) { if (buffer.endsParagraph(range.start + it)) 0 else change(before[it]) }
        if (after.contentEquals(before)) return false
        deleted = null
        history.begin(selection, history.capture(range.start, range.end))
        buffer.setMarks(range.start, after)
        pending = null
        addTrailingParagraph()
        return true
    }

    // Links

    /** What the Link button works on: the whole link when the selection is inside one, else the selection. */
    fun linkTarget(selection: TextSelection): EditorLinkTarget {
        val selected = wholeCharacters(selection)
        val range = links.around(selected.start)?.selection?.takeIf { it.start <= selected.start && it.end >= selected.end } ?: selected
        return EditorLinkTarget(range, typingState(range).link)
    }

    /**
     * Save in the Link dialog, with an address [LinkAddress.parse] gave. A selection takes the link,
     * hard breaks too, and code is left out. With a caret and no link there, the address goes in as
     * linked text. Returns the selection to set.
     */
    fun applyLink(address: String, target: EditorLinkTarget): TextSelection {
        val selection = target.selection
        if (!LinkHref.isKeptByWeb(address)) return selection
        val bits = buffer.links.bits(address)
        when {
            !selection.isCaret -> changeMarks(selection, selection) { MarkBits.add(it, bits) }
            // A link is on for the next letter only.
            target.href != null -> pending = Pending(selection.start, MarkBits.add(typingMarks(selection.start), bits))
            else -> return TextSelection(insert(address, bits, selection.start))
        }
        return selection
    }

    /** Remove in the Link dialog: the words stay and lose their link. Returns the selection to set. */
    fun removeLink(target: EditorLinkTarget): TextSelection {
        val selection = target.selection
        if (selection.isCaret) pending = Pending(selection.start, typingMarks(selection.start) and MarkBits.LINK.inv())
        else changeMarks(selection, selection) { it and MarkBits.LINK.inv() }
        return selection
    }

    /**
     * The right arrow at the end of a paragraph that ends in code or a link types a space without
     * it, so what comes next is plain (Tiptap's `exitable` marks). Returns the caret after it, or
     * null anywhere else, where the arrow only moves the caret.
     */
    fun exitMark(selection: TextSelection): Int? {
        val at = selection.start
        if (!selection.isCaret || buffer.contentEnd(at) != at || buffer.paragraphStart(at) == at) return null
        val before = buffer.marks(at - 1, at)[0]
        val left = if (before and CODE != 0) CODE else before and MarkBits.LINK
        if (left == 0) return null
        return insert(" ", typingMarks(at) and left.inv(), at).also { links.afterInsert(at, it) }
    }

    /** Puts [text], with these marks, at the caret as one undo step. Returns the caret after it. */
    private fun insert(text: String, marks: Int, at: Int): Int {
        val start = buffer.paragraphStart(at)
        val block = buffer.block(start)
        deleted = null
        pending = null
        val region = history.capture(at, at)
        history.begin(TextSelection(at), region)
        region.length += text.length
        buffer.replace(at, at, text)
        buffer.setMarks(at, IntArray(text.length) { marks })
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
        addTrailingParagraph()
        return at + text.length
    }

    /** Widens a selection that cuts an emoji's two halves apart. */
    private fun wholeCharacters(selection: TextSelection): TextSelection {
        fun cuts(i: Int) = i > 0 && i < buffer.text.length && buffer.text[i].isLowSurrogate() && buffer.text[i - 1].isHighSurrogate()
        return TextSelection(
            if (cuts(selection.start)) selection.start - 1 else selection.start,
            if (cuts(selection.end)) selection.end + 1 else selection.end,
        )
    }

    /**
     * Makes every paragraph the selection touches this block, a paragraph or a heading. One item
     * alone leaves its lists, unless others are nested in it ([ListTree.take]). Over several
     * paragraphs the items stay as they are, as in Tiptap's `setNode`. Returns whether anything
     * changed.
     */
    fun setBlock(block: EditorBlock, selection: TextSelection): Boolean {
        require(block !is EditorBlock.Item) { "a list is toggleList" }
        val selected = selectedParagraphs(selection)
        if (selected.size == 1 && buffer.block(selected[0]) is EditorBlock.Item) {
            if (lists.Around(selected[0], selected[0]).run { !tree.take(first, block) }) return false
            command(selection, selected[0]..selected[0]) { lists.change(selected[0]) { take(it.first, block) } }
            return true
        }
        val starts = selected.filter { buffer.block(it) !is EditorBlock.Item }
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

    /** The bullet, number and checklist buttons ([ListTree.toggle]). Returns whether anything changed. */
    fun toggleList(kind: ListKind, selection: TextSelection): Boolean = changeItems(selection) { toggle(kind, it) }

    /**
     * Ticks or unticks the box of the checklist item [at] is in, as a tap on the box does. [selection]
     * does not move. It is an edit: a save stores it, and undo takes it back in one step. Returns false,
     * with nothing changed, when [at] is in no such item.
     */
    fun toggleTask(at: Int, selection: TextSelection): Boolean {
        val start = buffer.paragraphStart(at)
        val item = (buffer.block(start) as? EditorBlock.Item)?.takeIf { it.kind == ListKind.TASK } ?: return false
        command(selection, start..start) { buffer.setBlock(start, buffer.paragraphEnd(start), item.copy(checked = !item.checked)) }
        return true
    }

    /** Shift+Tab: the selected items go one level out ([ListTree.lift]). Returns whether there were any. */
    fun liftItems(selection: TextSelection): Boolean =
        changeItems(selection) { selected -> itemsToLift(selected).also(::lift).isNotEmpty() }

    /** Tab: the selected items go one level in ([ListTree.sink]). Returns whether they could. */
    fun sinkItems(selection: TextSelection): Boolean = changeItems(selection, ListTree::sink)

    /** Whether Tab would change anything here, for a toolbar. */
    fun canSinkItems(selection: TextSelection): Boolean = lists.canChange(selectedParagraphs(selection), ListTree::sink)

    private fun changeItems(selection: TextSelection, change: ListTree.(IntRange) -> Boolean): Boolean {
        val starts = selectedParagraphs(selection)
        if (!lists.canChange(starts, change)) return false
        command(selection, starts.first()..starts.last()) { lists.change(starts.first(), starts.last(), change) }
        return true
    }

    /** A selection that ends just after a `\n` does not touch the paragraph that starts there. */
    private fun selectedParagraphs(selection: TextSelection): List<Int> {
        val starts = buffer.paragraphStarts(buffer.paragraphStart(selection.start), selection.end)
        return if (starts.size > 1 && starts.last() == selection.end) starts.dropLast(1) else starts
    }

    /**
     * A hard break in place of the selection. The break carries no mark, and the next letter
     * takes the marks from before it, but no link, as in Tiptap's `setHardBreak`. Returns the new caret.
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
        val lastBlock = buffer.block(buffer.paragraphStart(range.end))
        val joins = buffer.paragraphStart(range.end) > start
        history.begin(selection, region)
        region.length += 1 - (range.end - at)
        buffer.replace(at, range.end, "\n")
        buffer.setMarks(at, intArrayOf(MarkBits.BREAK))
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
        links.afterInsert(at, at + 1)
        if (joins) lists.change(start) { followOn(lastBlock, it.last) }
        addTrailingParagraph()
        pending = if (keepsMarks) Pending(at + 1, marks and MarkBits.LINK.inv()) else null
        return at + 1
    }

    /**
     * Pastes [slice] over the selection, as ProseMirror's `replaceSelection` does inside what the
     * editor holds. Returns the selection to set: the caret after the pasted text.
     *
     * - The first block's text joins the paragraph at the caret, which keeps its block. At the
     *   start of a plain paragraph it takes the first block's instead.
     * - What was after the caret ends up after the last block's text.
     * - In a list item, a pasted list that comes first joins the item's list, and what follows it
     *   goes after that. After a pasted paragraph a list is nested in the item. An item holds one
     *   paragraph here, so another pasted paragraph or heading becomes the next item.
     * - An address alone, over selected words, links those words and leaves them selected.
     */
    fun paste(slice: PasteSlice, selection: TextSelection): TextSelection {
        val range = wholeCharacters(selection)
        if (slice.blocks.isEmpty()) return TextSelection(range.end)
        linkOver(range, slice)?.let { href ->
            val bits = buffer.links.bits(href)
            changeMarks(range, selection) { MarkBits.add(it, bits) }
            return range
        }
        val at = range.start
        val start = buffer.paragraphStart(at)
        val target = buffer.block(start)
        val replaced = buffer.block(buffer.paragraphStart(range.end))
        val blocks = pastedBlocks(slice, target, atStart = at == start && target == EditorBlock.Paragraph)
        val text = slice.blocks.joinToString("\n") { it.text }
        val marks = slice.blocks.flatMapIndexed { i, block -> (if (i > 0) listOf(0) else emptyList()) + block.marks.map { slice.links.move(it, buffer.links) } }

        deleted = null
        pending = null
        val region = history.capture(at, range.end)
        history.begin(selection, region)
        region.length += text.length - (range.end - at)
        buffer.replace(at, range.end, text)
        buffer.setMarks(at, marks.toIntArray())
        var paragraph = start
        var last = start
        for (block in blocks) {
            last = paragraph
            paragraph = buffer.paragraphEnd(paragraph)
            buffer.setBlock(last, paragraph, block)
        }
        links.afterInsert(at, at + text.length)
        lists.change(start, last) { followOn(replaced, it.last) }
        addTrailingParagraph()
        return TextSelection(at + text.length)
    }

    /** The address a paste over [range] links it to (Tiptap's `pasteHandler`), or null for an ordinary paste. */
    private fun linkOver(range: TextSelection, slice: PasteSlice): String? {
        val text = slice.address?.takeIf { !range.isCaret } ?: return null
        val href = Linkify.find(text).firstOrNull { it.value == text }?.let(EditorLinks::addressOf) ?: return null
        val marks = buffer.marks(range.start, range.end)
        return href.takeIf { marks.indices.any { !buffer.endsParagraph(range.start + it) && marks[it] and CODE == 0 } }
    }

    private fun pastedBlocks(slice: PasteSlice, target: EditorBlock, atStart: Boolean): List<EditorBlock> {
        // Lists of their own, and a tree: a page can have a list in an item with no text.
        val numbers = mutableMapOf<Int, Int>()
        val pasted = ListTree(slice.blocks.map { it.block.withLists { list -> numbers.getOrPut(list, lists::newList) } }, lists::newList)
        pasted.repair()
        val into = (target as? EditorBlock.Item)?.path
        val first = pasted.path(0)
        var isAfterFirst = false
        return pasted.blocks.mapIndexed { i, block ->
            val path = pasted.path(i)
            when {
                i == 0 && !atStart -> target
                into == null -> block
                first == null -> block.itemIn(into + path.orEmpty())
                !isAfterFirst && path?.isIn(first) == true -> block.itemIn(into + path.drop(1))
                else -> {
                    isAfterFirst = true
                    if (path == null && into.size == 1) block else block.itemIn(into.dropLast(1) + path.orEmpty())
                }
            }
        }
    }

    /** A pasted block as an item of the last of these lists. A pasted tick stays when that is a checklist. */
    private fun EditorBlock.itemIn(path: List<ListLevel>) = (this as? EditorBlock.Item)?.movedTo(path) ?: EditorBlock.Item(path)

    private fun EditorBlock.withLists(number: (Int) -> Int) =
        if (this is EditorBlock.Item) copy(path = path.map { it.copy(list = number(it.list)) }) else this

    /** What Copy and Cut put on the clipboard, or null for a caret. */
    fun copy(selection: TextSelection): CopiedText? {
        val range = wholeCharacters(selection)
        if (range.isCaret) return null
        val start = buffer.paragraphStart(range.start)
        return CopiedText.of(
            EditorText(
                buffer.text.substring(range.start, range.end),
                buffer.marks(range.start, range.end),
                buffer.paragraphStarts(start, range.end).map(buffer::block),
                buffer.links,
            ),
        )
    }

    /**
     * The marks plain text takes when it is pasted here (ProseMirror's `$from.marks()`): of the
     * letter before, or at the start of a paragraph of the letter after. A mark switched on with
     * nothing typed does not count.
     */
    fun pasteMarks(selection: TextSelection): PasteMarks {
        val at = selection.start
        val bits = when {
            buffer.paragraphStart(at) < at -> buffer.marks(at - 1, at)[0].letters
            buffer.contentEnd(at) > at -> buffer.marks(at, at + 1)[0].letters
            else -> 0
        }
        return PasteMarks(bits, buffer.links)
    }

    /**
     * An empty paragraph after a heading or a list at the end of the note, as Tiptap's TrailingNode adds.
     * Every save adds it too. Android draws an empty last line in the plain style, whatever its
     * block. Only after an edit, never when a note opens.
     */
    private fun addTrailingParagraph() {
        val end = buffer.text.length
        val last = buffer.paragraphStart(end)
        val block = buffer.block(last)
        if (block == EditorBlock.Paragraph) return
        history.resize(history.cover(end, end), 1)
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
        val CODE = MarkBits.of(EditableMark.CODE)

        /** The marks of a letter typed next to this character: a hard break passes on its marks, not that it is a break. */
        val Int.letters: Int get() = this and MarkBits.BREAK.inv()
    }
}
