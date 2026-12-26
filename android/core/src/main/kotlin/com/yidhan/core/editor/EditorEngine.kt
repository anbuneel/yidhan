package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.LinkHref
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_QUOTE_DEPTH

/** What the next typed letter takes, for the toolbar. */
data class TypingState(val block: EditorBlock, val marks: Set<EditableMark>, val link: String? = null, val isQuoted: Boolean = false)

/** What a key did, for the host. */
enum class KeyResult {
    /** An ordinary edit. The host makes it, as typing. */
    ORDINARY,

    /** The engine changed the note. The caret stays. */
    EDITED,

    /** The note did not change, and the caret goes to the start of the next paragraph. */
    NEXT_PARAGRAPH,

    /** Backspace right after typed text became a quote, a code block or a rule: the host runs undo, and the text is back. */
    UNDO,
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
 * Backspace and Delete with a caret, first: at the edge of a list, a quote or a rule they are not a
 * plain delete.
 *
 * Quotes, code blocks and rules follow Tiptap's Blockquote, CodeBlock and HorizontalRule, and
 * ProseMirror's `joinBackward` and `joinForward`. Two rules hold after every edit: code has no marks, and
 * a rule has no text.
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

    /** The caret after a block rule ran ([BlockRule]), while Backspace takes it back. */
    private var ruleEnd: Int? = null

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

        /** The caret was at the end of the paragraph, and what it holds is typed at. */
        val isAtEnd get() = selection.isCaret && old.isEmpty() && start == region.at + region.before.text.length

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
        forgetTyping()
        emptyIsNoBlocks = document.blocks.isEmpty()
        val text = EditorText.of(document, buffer.links)
        lists.load(text.blocks)
        buffer.show(text)
    }

    /** The note as the text view holds it now, a word still being composed included. */
    internal val document: EditableDocument
        get() {
            val text = buffer.slice(0, buffer.text.length)
            val nothing = emptyIsNoBlocks && text.text.isEmpty() && text.blocks.single() == EditorBlock.Paragraph()
            return if (nothing) EditableDocument(emptyList()) else text.document()
        }

    // Typing

    /** Before [count] characters at [at] are replaced by someone other than the engine. */
    fun willChange(at: Int, count: Int, selection: TextSelection) {
        val word = deleted?.takeIf { correcting && count == 0 && it.start == at }
        forgetTyping()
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
        if (new == "\n" && change.isAtEnd && returned(change)) return true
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
        if (inserted.isNotEmpty()) runBlockRule(at + inserted.length)
        return true
    }

    /** What Return does at the end of a paragraph besides starting a new one. False when it does nothing else. */
    private fun returned(change: Change): Boolean {
        val block = change.firstBlock
        val text = change.region.before.text
        val rule = BlockRule.matching("$text\n").takeIf { canRunRule(block, change.region.at, change.start) }
        val leavesCode = block is EditorBlock.Code && text.endsWith("\n\n")
        val leavesQuote = text.isEmpty() && block.quotes.isNotEmpty() && (block is EditorBlock.Paragraph || block is EditorBlock.Heading)
        if (rule == null && !leavesCode && !leavesQuote) return false

        history.begin(change.selection, change.region)
        if (leavesCode) {
            // The two empty lines go, and the typed `\n` ends the block (Tiptap's `exitOnTripleEnter`).
            buffer.replace(change.start - 2, change.start, "")
            change.region.length -= 1
            val after = change.start - 1
            buffer.setMarks(after - 1, intArrayOf(0))
            buffer.setBlock(change.region.at, after, block)
            buffer.setBlock(after, buffer.paragraphEnd(after), EditorBlock.Paragraph(block.quotes))
            addTrailingParagraph()
        } else {
            buffer.replace(change.start, change.start + 1, "")
            buffer.setBlock(change.region.at, buffer.paragraphEnd(change.start), block)
            if (rule != null) apply(rule, change.region, change.start)
            // ProseMirror's `liftEmptyBlock`: in the middle of a quote the second half starts here.
            else lists.change(change.start) { if (isAtQuoteEdge(it.first)) leaveQuote(it.first) else splitQuote(it.first) }
        }
        pending = null
        return true
    }

    // Text that becomes a block

    /**
     * Whether a [BlockRule] may run on the text before [caret] in a paragraph: not in code or a rule, and
     * not beside inline code. In a list item the web allows a rule only, inside the item (K8-5).
     */
    private fun canRunRule(block: EditorBlock, start: Int, caret: Int): Boolean {
        if (!block.holdsMarks || block is EditorBlock.Item || block.quotes.size >= MAX_QUOTE_DEPTH) return false
        val beside = if (caret > start) caret - 1 else caret
        return beside >= buffer.text.length || buffer.marks(beside, beside + 1)[0] and CODE == 0
    }

    /** Runs the rule the text before [caret], just typed, matches, as an undo step of its own. */
    private fun runBlockRule(caret: Int) {
        // The longest text that matches is short, but for the spaces before a `>`.
        val near = maxOf(0, caret - BlockRule.LONGEST)
        val start = (caret - 1 downTo near).firstOrNull { buffer.text[it] == '\n' }?.plus(1) ?: near
        val rule = BlockRule.matching(buffer.text.substring(start, caret)) ?: return
        if (start != buffer.paragraphStart(caret) || !canRunRule(buffer.block(start), start, caret)) return
        val region = history.capture(caret, caret)
        history.begin(TextSelection(caret), region)
        apply(rule, region, caret)
        pending = null
    }

    /** The text from the paragraph's start to [caret] goes, and the paragraph becomes the block, or a rule comes before it. */
    private fun apply(rule: BlockRule, region: EditorHistory.Region, caret: Int) {
        val start = region.at
        val block = buffer.block(start)
        if (rule == BlockRule.RULE) {
            // Put in before the text goes, so that a caret after it stays after it.
            buffer.replace(start, start, "\n")
            buffer.setMarks(start, intArrayOf(0))
            buffer.replace(start + 1, caret + 1, "")
            region.length += 1 - (caret - start)
            buffer.setBlock(start, start + 1, EditorBlock.Rule(block.quotes))
            buffer.setBlock(start + 1, buffer.paragraphEnd(start + 1), block)
        } else {
            buffer.replace(start, caret, "")
            region.length -= caret - start
            buffer.setBlock(start, buffer.paragraphEnd(start), block)
            if (rule == BlockRule.CODE) makeCode(start) else lists.change(start) { quote(it.first) }
        }
        addTrailingParagraph()
        ruleEnd = if (rule == BlockRule.RULE) start + 1 else start
    }

    /** The paragraph at [start] becomes a code block. Its hard breaks are the code's line ends. */
    private fun makeCode(start: Int) {
        buffer.setBlock(start, buffer.paragraphEnd(start), EditorBlock.Code(buffer.block(start).quotes))
        clearMarks(start)
    }

    /** Takes the marks and links off the paragraph at [start], and leaves its hard breaks. */
    private fun clearMarks(start: Int) {
        val marks = buffer.marks(start, buffer.contentEnd(start))
        if (marks.any { it.letters != 0 }) buffer.setMarks(start, IntArray(marks.size) { marks[it] and MarkBits.BREAK })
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

    /** From one list or quote into another: what followed the paragraph [old] in its own goes on in those of the one at [at]. */
    private fun ListTree.followOn(old: EditorBlock, at: Int) {
        continueQuotes(at + 1, old.quotes, blocks[at].quotes)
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
        val lineEnd = if (change.firstBlock is EditorBlock.Code) MarkBits.BREAK else 0
        val typed = pending?.takeIf { it.at == change.start + prefix }?.marks
            ?: if (replacing) change.marksAfter(prefix) ?: 0 else inherited(change, new, prefix)
        return IntArray(new.length) {
            when {
                it < prefix -> change.oldMarks[it]
                it >= new.length - suffix -> change.oldMarks[change.old.length - (new.length - it)]
                new[it] == '\n' -> lineEnd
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
            Left.PLAIN -> EditorBlock.Paragraph()
            Left.LAST -> change.blockAfter.maxBy { it.key }.value
            Left.NOTHING, null -> change.firstBlock
        }
        // Text on a rule takes its place. Return on it starts a paragraph after it.
        fun withText(block: EditorBlock) = if (block is EditorBlock.Rule && buffer.contentEnd(start) > start) EditorBlock.Paragraph(block.quotes) else block
        block = withText(block)
        for (i in new.indices) {
            if (new[i] != '\n' || marks[i] and MarkBits.BREAK != 0) continue
            val next = change.start + i + 1
            val item = block as? EditorBlock.Item
            val isTyped = i >= prefix && i < new.length - suffix
            val opens = isTyped && next - 1 == start
            val before = when {
                opens && item != null -> item.unchecked
                // Return at the start of a heading puts an empty paragraph above it.
                opens && block is EditorBlock.Heading && buffer.contentEnd(next) > next -> EditorBlock.Paragraph(block.quotes)
                else -> block
            }
            buffer.setBlock(start, next, before)
            start = next
            block = when {
                item != null && isTyped -> if (opens) item else item.unchecked
                i < prefix -> change.blockAfter[i] ?: block
                i >= new.length - suffix -> change.blockAfter[change.old.length - (new.length - i)] ?: block
                // Return at the end of a heading starts a paragraph.
                block is EditorBlock.Heading && buffer.contentEnd(next) == next -> EditorBlock.Paragraph(block.quotes)
                block is EditorBlock.Rule -> EditorBlock.Paragraph(block.quotes)
                else -> block
            }.let(::withText)
        }
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
        if (block is EditorBlock.Code && change.blockAfter.isNotEmpty()) clearMarks(start)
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
        if (!isItem && change.old == "\n") {
            // Backspace after a quote joins the paragraph to the quote's last one, an empty one too.
            val joins = change.selection == TextSelection(change.start + 1) && change.firstBlock.quotes != change.blockAfter.getValue(0).quotes
            return if (joins && change.firstBlock !is EditorBlock.Rule) null else Left.LAST
        }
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
        // From the start of one paragraph to the start of another, only whole ones go.
        if (change.endsParagraph(change.old.lastIndex) && !(isItem && blocks[last] is EditorBlock.Item)) return Left.LAST
        val startsList = tree.listStart(first) == first
        val level = change.firstBlock.quotes.shared(blocks[last].quotes)
        if (level < maxOf(change.firstBlock.quotes.size, blocks[last].quotes.size) || level > 0 && !isItem) {
            return when {
                endsParagraph && tree.isWhole(first..last) && (isItem || blocks[last] is EditorBlock.Item) -> Left.NOTHING
                tree.startsWhole(first, level) && !(endsParagraph && tree.endsWhole(last, level)) -> Left.LAST
                else -> null
            }
        }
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
        if (!selection.isCaret) return KeyResult.ORDINARY
        if (ruleEnd == at) return KeyResult.UNDO
        if (buffer.paragraphStart(at) != at) return KeyResult.ORDINARY
        val before = buffer.previousParagraph(at)
        val item = buffer.block(at) as? EditorBlock.Item ?: return backspace(selection, before, buffer.block(at))
        val afterChecklist = item.path.size == 1 && item.kind != ListKind.TASK &&
            (before?.let(buffer::block) as? EditorBlock.Item)?.takeIf { it.quotes == item.quotes }?.path?.first()?.isTask == true
        command(selection, at..at) {
            lists.change(at) { lift(it.toList()) }
            if (afterChecklist) joinTo(before, at)
        }
        return KeyResult.EDITED
    }

    /**
     * Backspace at the start of [block], which is no item. [before] is where the paragraph before starts.
     *
     * - The caret on a rule deletes it. So does the caret after it, but in an empty paragraph that
     *   paragraph goes, and the caret is on the rule.
     * - An empty code block, or one that starts the note, becomes a paragraph outside every quote. So does an
     *   empty heading that starts the note.
     * - A paragraph leaves its quote, one level. The first of a quote right after another joins the two.
     * - After a quote its text joins the quote's last paragraph. When a list or a rule is last, it moves in
     *   after that.
     */
    private fun backspace(selection: TextSelection, before: Int?, block: EditorBlock): KeyResult {
        val at = selection.start
        val isEmpty = buffer.contentEnd(at) == at
        fun edit(change: ListTree.(Int) -> Unit) = KeyResult.EDITED.also { command(selection, at..at) { lists.change(at) { change(it.first) } } }
        if (block is EditorBlock.Rule) return KeyResult.EDITED.also { command(selection, at..at) { removeRule(at) } }
        val startsNote = before == null && block.quotes.isEmpty()
        val above = before?.let(buffer::block)
        // After a list it joins the last item, in a quote too.
        if (above is EditorBlock.Item && above.quotes == block.quotes) return KeyResult.ORDINARY
        if (block is EditorBlock.Code && (isEmpty || startsNote) || block is EditorBlock.Heading && isEmpty && before == null) return edit {
            leaveQuotes(it)
            blocks[it] = EditorBlock.Paragraph()
        }
        if (before == null) return if (block.quotes.isEmpty()) KeyResult.ORDINARY else edit(ListTree::leaveQuote)
        val level = block.quotes.shared(above!!.quotes)
        return when {
            block.quotes.size > level -> edit { if (above.quotes.size > level) joinQuoteBefore(it, level) else leaveQuote(it) }
            block.quotes.isNotEmpty() -> edit(ListTree::leaveQuote)
            above.quotes.isNotEmpty() ->
                if (above.quotes.size == 1 && above !is EditorBlock.Item && above !is EditorBlock.Rule) KeyResult.ORDINARY
                else edit { moveIntoQuoteBefore(it, 0) }
            above is EditorBlock.Rule -> KeyResult.EDITED.also {
                command(selection, before..at) { if (isEmpty) joinTo(before, at) else removeRule(before) }
            }
            else -> KeyResult.ORDINARY
        }
    }

    /** Deletes the rule at [start], as part of the step in progress. The last paragraph of the note becomes a plain one. */
    private fun removeRule(start: Int) {
        if (buffer.text.isEmpty()) buffer.setBlock(start, start, EditorBlock.Paragraph()) else removeEmptyParagraph(start)
        lists.change(buffer.paragraphStart(minOf(start, buffer.text.length))) {}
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
        val level = block.quotes.shared(after.quotes)
        return when {
            // An empty item only lets the caret out of its list. An empty nested one takes a paragraph's text.
            block is EditorBlock.Item && start == at && after !is EditorBlock.Item && (block.path.size == 1 || after !is EditorBlock.Paragraph) -> KeyResult.NEXT_PARAGRAPH
            // An empty paragraph goes, and so does a rule the caret is on.
            block !is EditorBlock.Item && start == at -> {
                // One alone in its quote stays: a quote is never empty.
                val isAlone = block !is EditorBlock.Rule && block.quotes.isNotEmpty() && lists.Around(start, start).run { tree.isWhole(first..first) }
                if (isAlone) KeyResult.NEXT_PARAGRAPH else KeyResult.ORDINARY
            }
            // At the end of a quote what follows moves into it, and another quote joins it. After a nested item
            // the text joins that item, as it does outside a quote.
            block.quotes.size > level -> {
                if (block is EditorBlock.Item && block.path.size > 1 && after.quotes.size == level && after.holdsMarks && after !is EditorBlock.Item) return KeyResult.ORDINARY
                command(selection, next..next) {
                    lists.change(next) {
                        if (after.quotes.size == level) return@change moveIntoQuoteBefore(it.first, level)
                        joinQuoteBefore(it.first, level)
                        // Two lists that then meet are one, when they are of a kind.
                        if (block is EditorBlock.Item && after is EditorBlock.Item) join(it.first)
                    }
                }
                KeyResult.EDITED
            }
            // Before a quote its first paragraph leaves it, or its first item leaves its list.
            after.quotes.size > level -> {
                if (start == at) return KeyResult.NEXT_PARAGRAPH
                command(selection, next..next) { lists.change(next) { if (after is EditorBlock.Item) lift(it.toList()) else leaveQuote(it.first) } }
                KeyResult.EDITED
            }
            after is EditorBlock.Rule -> {
                if (block is EditorBlock.Item) return KeyResult.NEXT_PARAGRAPH
                command(selection, start..next) { removeRule(next) }
                KeyResult.EDITED
            }
            // The paragraph after a list joins it as an item. After a nested item, the text joins that item.
            block is EditorBlock.Item && block.path.size == 1 && after is EditorBlock.Paragraph -> {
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
        forgetTyping()
        pending = null
        history.begin(selection, history.capture(range.first, range.last))
        change()
        addTrailingParagraph()
    }

    /** What the next letter typed at this selection takes. */
    fun typingState(selection: TextSelection): TypingState {
        val block = buffer.block(buffer.paragraphStart(selection.start))
        if (selection.isCaret) return typingMarks(selection.start).let { TypingState(block, MarkBits.marks(it), buffer.links.href(it), block.quotes.isNotEmpty()) }
        val isQuoted = block.quotes.isNotEmpty() && selectedParagraphs(selection).all { buffer.block(it).quotes.isNotEmpty() }
        return TypingState(block, MarkBits.marks(marksOn(selection)), links.activeIn(selection), isQuoted)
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
     * counts against one, as in Tiptap's `isMarkActive`. Nor does a code block.
     */
    private fun marksOn(range: TextSelection): Int {
        var some = 0
        var every = -1
        val code = codeIn(range)
        buffer.marks(range.start, range.end).forEachIndexed { i, marks ->
            if (buffer.text[range.start + i] == '\n' && marks.letters == 0 || code.any { range.start + i in it }) return@forEachIndexed
            some = some or marks
            if (marks and CODE == 0) every = every and marks
        }
        return some and every
    }

    /** Where the code blocks are that [range] touches. */
    private fun codeIn(range: TextSelection): List<IntRange> = buffer.paragraphStarts(buffer.paragraphStart(range.start), range.end)
        .filter { buffer.block(it) is EditorBlock.Code }.map { it until buffer.paragraphEnd(it) }

    private fun isInCode(at: Int) = buffer.block(buffer.paragraphStart(at)) is EditorBlock.Code

    /**
     * Switches a mark on or off. A code block has none. With a caret it changes only what the next letter takes, and
     * the note not at all. Code takes the place of every other mark, and nothing goes on code
     * ([MarkBits.add]). Returns whether the note changed.
     */
    fun toggleMark(mark: EditableMark, selection: TextSelection): Boolean {
        val bit = MarkBits.of(mark)
        if (selection.isCaret) {
            if (!buffer.block(buffer.paragraphStart(selection.start)).holdsMarks) return false
            val marks = typingMarks(selection.start)
            pending = Pending(selection.start, if (marks and bit != 0) marks and bit.inv() else MarkBits.add(marks, bit))
            return false
        }
        val range = wholeCharacters(selection)
        val on = marksOn(range) and bit == 0
        return changeMarks(range, selection) { if (on) MarkBits.add(it, bit) else it and bit.inv() }
    }

    /** Gives each letter and hard break of [range] outside a code block other marks, as one undo step. Returns whether any changed. */
    private inline fun changeMarks(range: TextSelection, selection: TextSelection, change: (Int) -> Int): Boolean {
        val before = buffer.marks(range.start, range.end)
        val code = codeIn(range)
        val after = IntArray(before.size) { i ->
            if (buffer.endsParagraph(range.start + i)) 0 else if (code.any { range.start + i in it }) before[i] else change(before[i])
        }
        if (after.contentEquals(before)) return false
        forgetTyping()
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
     * linked text, but not in a code block. Returns the selection to set.
     */
    fun applyLink(address: String, target: EditorLinkTarget): TextSelection {
        val selection = target.selection
        if (!LinkHref.isKeptByWeb(address) || selection.isCaret && !buffer.block(buffer.paragraphStart(selection.start)).holdsMarks) return selection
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
        forgetTyping()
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
     * Makes every paragraph the selection touches this block: a paragraph, a heading or a code block
     * (Tiptap's `setNode`). Each stays in its quotes, and items and rules stay as they are. With nothing
     * but items selected, or one paragraph that already is this block, they leave their lists and quotes
     * instead ([ListTree.free]). Paragraph does that to one item only. Returns whether anything changed.
     */
    fun setBlock(block: EditorBlock, selection: TextSelection): Boolean {
        require(block !is EditorBlock.Item && block !is EditorBlock.Rule) { "a list is toggleList, a rule insertRule" }
        val selected = selectedParagraphs(selection)
        val starts = selected.filter { start -> buffer.block(start).let { it !is EditorBlock.Rule && it !is EditorBlock.Item } }
        val isAll = starts.all { buffer.block(it).inQuotes(emptyList()) == block }
        val isItems = selected.all { buffer.block(it) is EditorBlock.Item } && (selected.size == 1 || block !is EditorBlock.Paragraph)
        if (isItems || isAll && selected.size == 1 && starts.size == 1) {
            if (!lists.canChange(selected) { free(it, block) }) return false
            command(selection, selected.first()..selected.last()) {
                lists.change(selected.first(), selected.last()) { free(it, block) }
                if (block is EditorBlock.Code) selected.filter { buffer.block(it) is EditorBlock.Code }.forEach(::clearMarks)
            }
            return true
        }
        if (isAll) return false
        forgetTyping()
        pending = null
        history.begin(selection, history.capture(starts.first(), starts.last()))
        for (start in starts) {
            buffer.setBlock(start, buffer.paragraphEnd(start), block.inQuotes(buffer.block(start).quotes))
            if (block is EditorBlock.Code) clearMarks(start)
        }
        addTrailingParagraph()
        return true
    }

    /** The heading buttons: a heading, or a paragraph when all of the selection already is that heading. */
    fun toggleHeading(level: HeadingLevel, selection: TextSelection): Boolean {
        val on = selectedParagraphs(selection).all { (buffer.block(it) as? EditorBlock.Heading)?.level == level }
        return setBlock(if (on) EditorBlock.Paragraph() else EditorBlock.Heading(level), selection)
    }

    /** The Code block button: each selected paragraph a code block of its own, or a paragraph when all of them are code. */
    fun toggleCode(selection: TextSelection): Boolean {
        val on = selectedParagraphs(selection).map(buffer::block).filter { it !is EditorBlock.Rule }.all { it is EditorBlock.Code }
        return setBlock(if (on) EditorBlock.Paragraph() else EditorBlock.Code(), selection)
    }

    /** The Quote button ([ListTree.toggleQuote]). Returns whether anything changed. */
    fun toggleQuote(selection: TextSelection): Boolean = changeItems(selection, ListTree::toggleQuote)

    /** Whether the Rule button works here. In a list item the web puts the rule inside the item, which holds one paragraph here (K8-5). */
    fun canInsertRule(selection: TextSelection): Boolean =
        listOf(selection.start, selection.end).none { buffer.block(buffer.paragraphStart(it)) is EditorBlock.Item }

    /**
     * The Rule button (Tiptap's `setHorizontalRule`): a rule in place of the selection, or of the empty
     * paragraph the caret is in. At the start of a paragraph it goes before it, at the end after it,
     * and in the middle it splits it. When nothing follows it in its quote, an empty paragraph does.
     * Returns the new caret, after the rule, or null when it cannot go here.
     */
    fun insertRule(selection: TextSelection): Int? {
        if (!canInsertRule(selection)) return null
        val range = wholeCharacters(selection)
        val start = buffer.paragraphStart(range.start)
        val first = buffer.block(start)
        val last = buffer.block(buffer.paragraphStart(range.end))
        val rule = EditorBlock.Rule(first.quotes)
        val isAtEnd = buffer.contentEnd(range.end) == range.end
        // The paragraph's own `\n` ends the rule, unless some of its text comes after it.
        val keepsFirst = range.start > start || buffer.contentEnd(start) == start && if (range.isCaret) first is EditorBlock.Code else first !is EditorBlock.Rule
        val before = if (keepsFirst) "\n" else ""
        val text = if (isAtEnd && range.isCaret) before else "$before\n"
        forgetTyping()
        pending = null
        val region = history.capture(range.start, range.end)
        history.begin(selection, region)
        region.length += text.length - (range.end - range.start)
        buffer.replace(range.start, range.end, text)
        buffer.setMarks(range.start, IntArray(text.length))
        val at = range.start + before.length
        if (before.isNotEmpty()) buffer.setBlock(start, at, first)
        buffer.setBlock(at, buffer.paragraphEnd(at), rule)
        if (text.length > before.length) buffer.setBlock(at + 1, buffer.paragraphEnd(at + 1), if (last is EditorBlock.Rule) EditorBlock.Paragraph(last.quotes) else last)
        val next = buffer.nextParagraph(at)
        if (text == before && (next == null || buffer.block(next).quotes.shared(rule.quotes) < rule.quotes.size)) {
            val own = history.cover(at, at)
            buffer.replace(at, at, "\n")
            buffer.setMarks(at, intArrayOf(0))
            history.resize(own, 1)
            buffer.setBlock(at, at + 1, rule)
            buffer.setBlock(at + 1, buffer.paragraphEnd(at + 1), EditorBlock.Paragraph(rule.quotes))
        }
        lists.change(at) { followOn(last, it.last) }
        addTrailingParagraph()
        return at + 1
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
     * takes the marks from before it, but no link, as in Tiptap's `setHardBreak`. In a code block, or on a
     * rule, it starts a paragraph after it instead, and a selection stays (`exitCode`). Returns the new caret.
     */
    fun insertHardBreak(selection: TextSelection): Int {
        val range = wholeCharacters(selection)
        val at = range.start
        val start = buffer.paragraphStart(at)
        val block = buffer.block(start).let {
            if (!it.holdsMarks && buffer.contentEnd(at) >= range.end) return paragraphAfter(start, selection)
            if (it is EditorBlock.Rule) EditorBlock.Paragraph(it.quotes) else it
        }
        forgetTyping()
        val keepsMarks = block.holdsMarks && (pending?.at == at || buffer.paragraphStart(range.end) < range.end)
        val marks = typingMarks(at)
        val region = history.capture(at, range.end)
        val lastBlock = buffer.block(buffer.paragraphStart(range.end))
        val joins = buffer.paragraphStart(range.end) > start
        history.begin(selection, region)
        region.length += 1 - (range.end - at)
        buffer.replace(at, range.end, "\n")
        buffer.setMarks(at, intArrayOf(MarkBits.BREAK))
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
        if (block is EditorBlock.Code) clearMarks(start)
        links.afterInsert(at, at + 1)
        if (joins) lists.change(start) { followOn(lastBlock, it.last) }
        addTrailingParagraph()
        pending = if (keepsMarks) Pending(at + 1, marks and MarkBits.LINK.inv()) else null
        return at + 1
    }

    /** An empty paragraph after the one at [start], in the same quotes. Returns where it is. */
    private fun paragraphAfter(start: Int, selection: TextSelection): Int {
        val block = buffer.block(start)
        val end = buffer.contentEnd(start)
        forgetTyping()
        pending = null
        val region = history.capture(end, end)
        history.begin(selection, region)
        region.length++
        buffer.replace(end, end, "\n")
        buffer.setMarks(end, intArrayOf(0))
        buffer.setBlock(start, end + 1, block)
        buffer.setBlock(end + 1, buffer.paragraphEnd(end + 1), EditorBlock.Paragraph(block.quotes))
        addTrailingParagraph()
        return end + 1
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
     * - Into a code block goes its text alone, each paragraph a line.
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
        // A paste on a rule takes its place, as typing does.
        val target = buffer.block(start).let { if (it is EditorBlock.Rule) EditorBlock.Paragraph(it.quotes) else it }
        val isInCode = target is EditorBlock.Code
        val replaced = buffer.block(buffer.paragraphStart(range.end))
        val atStart = at == start && takesPlace(slice.blocks[0].block, target, isEmpty = buffer.contentEnd(start) == start)
        val pasted = if (isInCode) slice.blocks else withPlaces(slice.blocks, target, atStart, rest = buffer.marks(range.end, buffer.contentEnd(range.end)))
        if (pasted.isEmpty()) return TextSelection(range.end)
        val blocks = if (isInCode) listOf(target) else pastedBlocks(pasted, target, atStart)
        val text = pasted.joinToString("\n") { it.text }
        val end = if (isInCode) MarkBits.BREAK else 0
        val marks = pasted.flatMapIndexed { i, block -> (if (i > 0) listOf(end) else emptyList()) + block.marks.map { slice.links.move(it, buffer.links) } }

        forgetTyping()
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
            if (block is EditorBlock.Code) clearMarks(last)
        }
        links.afterInsert(at, at + text.length)
        lists.change(start, last) { followOn(replaced, it.last) }
        addTrailingParagraph()
        // After a rule the caret goes to the next paragraph.
        return TextSelection(if (blocks.last() is EditorBlock.Rule) buffer.paragraphEnd(at + text.length) else at + text.length)
    }

    /** The address a paste over [range] links it to (Tiptap's `pasteHandler`), or null for an ordinary paste. */
    private fun linkOver(range: TextSelection, slice: PasteSlice): String? {
        val text = slice.address?.takeIf { !range.isCaret } ?: return null
        val href = Linkify.find(text).firstOrNull { it.value == text }?.let(EditorLinks::addressOf) ?: return null
        val marks = buffer.marks(range.start, range.end)
        return href.takeIf { !isInCode(range.start) && marks.indices.any { !buffer.endsParagraph(range.start + it) && marks[it] and CODE == 0 } }
    }

    /** Whether a paste at the start of [target] brings its first block's own kind, as ProseMirror's `defining` has it. */
    private fun takesPlace(first: EditorBlock, target: EditorBlock, isEmpty: Boolean) = when (target) {
        is EditorBlock.Paragraph -> true
        is EditorBlock.Heading -> first is EditorBlock.Rule || isEmpty && (first is EditorBlock.Code || first is EditorBlock.Heading || first.quotes.isNotEmpty())
        else -> false
    }

    /**
     * The pasted blocks with a place for the text around them. A rule has no text, so one that comes first
     * or last gets an empty paragraph for the text before or after the caret. So does code that comes last,
     * when that text, the [rest], has marks or hard breaks: the web does not put those into code. An item nested in another
     * can hold no rule (K8-5).
     */
    private fun withPlaces(blocks: List<PasteSlice.Block>, target: EditorBlock, atStart: Boolean, rest: IntArray): List<PasteSlice.Block> {
        val kept = if (target is EditorBlock.Item && target.path.size > 1) blocks.filter { it.block !is EditorBlock.Rule } else blocks
        fun place(block: EditorBlock) = PasteSlice.Block(block, "", IntArray(0))
        return buildList {
            if (kept.firstOrNull()?.block is EditorBlock.Rule && !atStart) add(place(EditorBlock.Paragraph()))
            addAll(kept)
            val last = kept.lastOrNull()?.block
            val keepsRest = last is EditorBlock.Rule && rest.isNotEmpty() || last is EditorBlock.Code && rest.any { it != 0 } && target !is EditorBlock.Item && (kept.size > 1 || atStart)
            if (keepsRest) add(place(if (target is EditorBlock.Heading) EditorBlock.Heading(target.level) else EditorBlock.Paragraph()))
        }
    }

    private fun pastedBlocks(blocks: List<PasteSlice.Block>, target: EditorBlock, atStart: Boolean): List<EditorBlock> {
        // Lists and quotes of their own, and a tree: a page can have a list in an item with no text.
        val numbers = mutableMapOf<Int, Int>()
        val pasted = ListTree(blocks.map { it.block.withLists { list -> numbers.getOrPut(list, lists::newList) } }, lists::newList)
        pasted.repair()
        // Where the first block joins the text there, the quote it was in does not come along. Nor does one
        // quote around all of it, into another quote.
        val outer = pasted.blocks[0].quotes
        val joined = if (!atStart) outer else outer.take(1).takeIf { target.quotes.isNotEmpty() && pasted.blocks.all { block -> block.quotes.shared(it) == 1 } }.orEmpty()
        for (i in pasted.blocks.indices) pasted.blocks[i] = pasted.blocks[i].run { inQuotes((target.quotes + quotes.drop(quotes.shared(joined))).take(MAX_QUOTE_DEPTH)) }
        val into = (target as? EditorBlock.Item)?.path
        val first = pasted.path(0)
        var isAfterFirst = false
        return pasted.blocks.mapIndexed { i, block ->
            val path = pasted.path(i)
            when {
                i == 0 && !atStart -> target
                into == null -> block
                // An item holds no rule (K8-5), so the list ends before it.
                block is EditorBlock.Rule -> block.also { isAfterFirst = true }
                first == null -> block.itemIn(into + path.orEmpty(), target.quotes)
                !isAfterFirst && path?.isIn(first) == true -> block.itemIn(into + path.drop(1), target.quotes)
                else -> {
                    isAfterFirst = true
                    if (path == null && into.size == 1) block else block.itemIn(into.dropLast(1) + path.orEmpty(), target.quotes)
                }
            }
        }
    }

    /** A pasted block as an item of the last of these lists. A pasted tick stays when that is a checklist. */
    private fun EditorBlock.itemIn(path: List<ListLevel>, quotes: List<Int>) =
        ((this as? EditorBlock.Item)?.movedTo(path) ?: EditorBlock.Item(path)).copy(quotes = quotes)

    private fun EditorBlock.withLists(number: (Int) -> Int) =
        (if (this is EditorBlock.Item) copy(path = path.map { it.copy(list = number(it.list)) }) else this).inQuotes(quotes.map(number))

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
        return PasteMarks(bits, buffer.links, isInCode(at))
    }

    /**
     * An empty paragraph after anything else at the end of the note, as Tiptap's TrailingNode adds.
     * Every save adds it too. Android draws an empty last line in the plain style, whatever its
     * block. Only after an edit, never when a note opens.
     */
    private fun addTrailingParagraph() {
        val end = buffer.text.length
        val last = buffer.paragraphStart(end)
        val block = buffer.block(last)
        if (block == EditorBlock.Paragraph()) return
        history.resize(history.cover(end, end), 1)
        buffer.replace(end, end, "\n")
        buffer.setMarks(end, intArrayOf(0))
        buffer.setBlock(last, end + 1, block)
        buffer.setBlock(end + 1, end + 1, EditorBlock.Paragraph())
    }

    /** Forgets a mark switched on, or a word deleted, at a caret that has moved away. */
    fun caretMoved(to: Int) {
        // During a change the caret moves before the letters are looked at.
        if (change != null) return
        if (pending?.at != to) pending = null
        if (deleted?.start != to) deleted = null
        if (ruleEnd != to) ruleEnd = null
    }

    // Undo

    val canUndo: Boolean get() = history.canUndo
    val canRedo: Boolean get() = history.canRedo

    /** Takes the last step back. [selection] is the one now; returns the one to set, or null when there is no step. */
    fun undo(selection: TextSelection): TextSelection? = history.undo(selection).also { forget() }
    fun redo(selection: TextSelection): TextSelection? = history.redo(selection).also { forget() }

    private fun forget() {
        pending = null
        forgetTyping()
    }

    private fun forgetTyping() {
        deleted = null
        ruleEnd = null
    }

    private companion object {
        val CODE = MarkBits.of(EditableMark.CODE)

        /** The marks of a letter typed next to this character: a hard break passes on its marks, not that it is a break. */
        val Int.letters: Int get() = this and MarkBits.BREAK.inv()
    }
}
