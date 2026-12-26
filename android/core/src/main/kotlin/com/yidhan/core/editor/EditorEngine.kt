package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.LinkHref
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_LIST_DEPTH
import com.yidhan.core.notehtml.MAX_QUOTE_DEPTH
import com.yidhan.core.notehtml.NoteTextAlign

/** What the next typed letter takes, for the toolbar. */
data class TypingState(val block: EditorBlock, val marks: Set<EditableMark>, val link: String? = null, val isQuoted: Boolean = false, val isCentred: Boolean = false)

/** What a key did, for the host. */
sealed interface KeyResult {
    /** An ordinary edit. The host makes it, as typing. */
    data object Ordinary : KeyResult

    /** All that the key does is done. [selection] is the one to set, and [isEdit] says whether the note changed. */
    data class Done(val selection: TextSelection, val isEdit: Boolean) : KeyResult

    /** Backspace right after typed text became something else: the host runs undo, and the text is back. */
    data object Undo : KeyResult
}

/**
 * The editor's rules, without Android. The rules are the web's (Tiptap and ProseMirror).
 *
 * Typing arrives as a change somebody else made: a keyboard's composing text, autocorrect, a
 * spelling suggestion, a paste, a hardware key. The host calls [willChange] before it and
 * [didChange] after it. Android moves spans by itself during a change and gets it wrong for an
 * editor (K4-1, RESULTS.md), so the engine keeps what was there, compares the letters, and
 * writes the marks and blocks back. What Android did to them in between does not matter.
 *
 * Commands (a mark, a block, a list, a hard break) and a paste go through a method here. So do
 * Backspace and Delete with a caret, first: at the edge of a block they are not a plain delete.
 *
 * Letters within one paragraph are handled here. What starts, joins or moves a block is not: the engine
 * builds a tree of the blocks around it ([Reach]), runs the web's own command on that ([TreeEdit]), and
 * writes the paragraphs that came out differently back.
 */
class EditorEngine internal constructor(private val buffer: EditorBuffer) {
    private val history = EditorHistory(buffer)
    private val links = EditorLinks(buffer)

    /** The marks the next letter typed at [Pending.at] takes: ProseMirror's stored marks. */
    private var pending: Pending? = null
    private var change: Change? = null

    /** The word a keyboard just deleted, while what it types next could be a correction of it. */
    private var deleted: Change? = null
    private var correcting = false

    /** The caret after typed text became something else ([BlockRule], [SmartTypography]), while Backspace takes it back. */
    private var ruleEnd: Int? = null

    /** The web's Smart typography, on as it is there until somebody turns it off. */
    var smartTypography = true

    /** The highest number a list or a quote has had since the note opened. Undo can bring an old one back, so none is used twice. */
    private var lastNumber = 0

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
        lastNumber = text.blocks.maxOf { block -> block.places.maxOfOrNull(Place::number) ?: 0 }
        buffer.show(text)
    }

    /** The note as the text view holds it now, a word still being composed included. */
    internal val document: EditableDocument
        get() {
            val text = buffer.slice(0, buffer.text.length)
            val nothing = emptyIsNoBlocks && text.text.isEmpty() && text.blocks.single() == EditorBlock.Paragraph()
            return if (nothing) EditableDocument(emptyList()) else text.document()
        }

    // The tree

    /**
     * All that a command on the paragraphs from [from] to [to] can reach, as it is or, with [before], as it was
     * before the keyboard changed that region: the whole quotes and lists they are in, and two blocks on each side.
     */
    private inner class Reach(from: Int, to: Int, before: EditorHistory.Region? = null) {
        /** Where it starts and ends in the text there is now. */
        val start: Int
        val end: Int
        val text: EditorText

        /** Where each paragraph of [text] starts in it, and then in the tree. */
        private val starts: List<Int>
        private val nodes: List<Int>
        val tree: TreeNode

        init {
            val first = before?.at ?: buffer.paragraphStart(from)
            val last = before?.let { it.at + it.length } ?: buffer.contentEnd(to)
            start = further(first, before?.before?.blocks?.first() ?: buffer.block(first), buffer::previousParagraph)
            val lastStart = further(last, before?.before?.blocks?.last() ?: buffer.block(buffer.paragraphStart(last)), buffer::nextParagraph)
            end = maxOf(last, buffer.contentEnd(lastStart))
            text = if (before == null) buffer.slice(start, end) else listOfNotNull(
                if (start < first) buffer.slice(start, first - 1) else null,
                before.before,
                if (last < end) buffer.slice(last + 1, end) else null,
            ).reduce(EditorText::plus)
            starts = text.starts()
            tree = text.tree()
            nodes = tree.leaves()
        }

        /** The paragraph two blocks further on, and the end of the quote or list that is in. */
        private fun further(from: Int, own: EditorBlock, next: (Int) -> Int?): Int {
            var at = from
            var block = own
            var more = 2
            while (true) {
                val following = next(at) ?: return at
                val new = buffer.block(following)
                if ((new.places.isEmpty() || new.places[0] != block.places.firstOrNull()) && more-- == 0) return at
                at = following
                block = new
            }
        }

        /** What is selected, in the tree. [selection] is in the note as [text] has it. */
        fun select(selection: TextSelection): TreeSelection {
            fun paragraph(at: Int) = starts.indexOfLast { it <= at - start }
            val from = paragraph(selection.start)
            val to = paragraph(selection.end)
            val isRule = text.blocks[from] is EditorBlock.Rule
            if (selection.isCaret && isRule) return TreeSelection(nodes[from], nodes[from] + 1, isNode = true)
            return TreeSelection(
                nodes[from] + if (isRule) 0 else selection.start - start - starts[from],
                nodes[to] + if (text.blocks[to] is EditorBlock.Rule) 1 else selection.end - start - starts[to],
            )
        }
    }

    /** What a command made of a [Reach]: the text to put in its place, and what is selected then, as places in the note. */
    private class Outcome(val text: EditorText, val selection: TextSelection)

    /** Runs [command] on the tree. Null when the web's schema refuses what it does, or lists or quotes would get too deep. */
    private inline fun outcome(reach: Reach, selection: TextSelection, command: TreeEdit.() -> Unit): Outcome? {
        val edit = TreeEdit(reach.tree, reach.select(selection))
        try {
            edit.command()
        } catch (_: TreeRefusal) {
            return null
        }
        if (edit.doc === reach.tree) return Outcome(reach.text, edit.selected(reach.start, reach.text))
        val text = EditorText.of(edit.doc, buffer.links) { ++lastNumber }
        if (text.blocks.any { it.places.count { place -> place is ListLevel } > MAX_LIST_DEPTH || it.places.count { place -> place is QuoteLevel } > MAX_QUOTE_DEPTH }) return null
        return Outcome(text, edit.selected(reach.start, text))
    }

    private fun TreeEdit.selected(start: Int, text: EditorText): TextSelection {
        val starts = text.starts()
        val nodes = doc.leaves()
        fun offset(pos: Int): Int {
            val i = nodes.indexOfLast { it <= pos }.coerceAtLeast(0)
            return start + starts[i] + if (text.blocks[i] is EditorBlock.Rule) 0 else pos - nodes[i]
        }
        return if (selection.isNode) TextSelection(offset(selection.from)) else TextSelection(offset(selection.from), maxOf(offset(selection.from), offset(selection.to)))
    }

    /**
     * Writes [outcome] over [reach], touching only the paragraphs that differ and those of [typed], which the
     * keyboard changed. Without a step in progress ([selection] is what was selected) it starts one. False when nothing changes.
     */
    private fun write(outcome: Outcome, reach: Reach, selection: TextSelection?, typed: EditorHistory.Region? = null): Boolean {
        val old = reach.text
        val new = outcome.text
        val oldStarts = old.starts()
        val newStarts = new.starts()
        fun same(i: Int, j: Int) = old.blocks[i] == new.blocks[j] && old.isParagraphSame(oldStarts, i, new, newStarts, j)
        if (typed == null && oldStarts.size == newStarts.size && oldStarts.indices.all { same(it, it) }) return false
        val least = minOf(oldStarts.size, newStarts.size)
        var first = (0 until least).firstOrNull { !same(it, it) } ?: least
        var after = (0 until least - first).firstOrNull { !same(oldStarts.lastIndex - it, newStarts.lastIndex - it) } ?: (least - first)
        if (typed != null) {
            first = minOf(first, oldStarts.indexOfLast { it <= typed.at - reach.start })
            after = minOf(after, oldStarts.count { it > typed.at - reach.start + typed.before.text.length })
        }
        // A paragraph that only came or went is written with one beside it, for the `\n` between.
        while (first + after >= least && least > 0) if (first > 0) first-- else if (after > 0) after-- else break

        val from = reach.start + oldStarts[first]
        val to = if (after == 0) reach.end else reach.end - (old.text.length - oldStarts[oldStarts.size - after]) - 1
        val target = new.paragraphs(newStarts, first, newStarts.size - after)
        val region = if (selection != null) history.capture(from, to).also { history.begin(selection, it) } else history.cover(from, to)
        val now = buffer.text.substring(from, to)
        // Never half an emoji.
        val prefix = now.commonPrefixWith(target.text).length.let { if (it > 0 && now[it - 1].isHighSurrogate()) it - 1 else it }
        val suffix = now.commonSuffixWith(target.text).length.coerceAtMost(minOf(now.length, target.text.length) - prefix)
            .let { if (it > 0 && now[now.length - it].isLowSurrogate()) it - 1 else it }
        if (prefix + suffix < maxOf(now.length, target.text.length)) buffer.replace(from + prefix, to - suffix, target.text.substring(prefix, target.text.length - suffix))
        history.resize(region, target.text.length - now.length)
        buffer.setMarks(from, target.marks)
        var start = from
        for (block in target.blocks) {
            val end = buffer.paragraphEnd(start)
            buffer.setBlock(start, end, block)
            start = end
        }
        return true
    }

    /** Runs a command on what is selected, as one undo step. Returns what is selected after it, or null when nothing changed. */
    private inline fun run(selection: TextSelection, command: TreeEdit.() -> Unit): TextSelection? {
        val reach = Reach(selection.start, selection.end)
        val outcome = outcome(reach, selection, command) ?: return null
        if (!write(outcome, reach, selection)) return null
        forgetTyping()
        pending = null
        addTrailingParagraph()
        return outcome.selection
    }

    /** Whether [command] would change anything, for a toolbar. */
    private inline fun would(selection: TextSelection, command: TreeEdit.() -> Unit): Boolean {
        val reach = Reach(selection.start, selection.end)
        return outcome(reach, selection, command).let { it != null && it.text != reach.text }
    }

    /** A command acts on blocks, and a selection that ends just after a `\n` does not touch the one that starts there. */
    private fun blocksOf(selection: TextSelection): TextSelection =
        if (!selection.isCaret && buffer.paragraphStart(selection.end) == selection.end) TextSelection(selection.start, maxOf(selection.start, selection.end - 1)) else selection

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

    /**
     * Where the caret goes after the change [didChange] saw, or null when Android has it in the right place.
     */
    var caretAfterTyping: TextSelection? = null
        private set

    /** After that change, which put [count] characters there. Returns false when it changed nothing. */
    fun didChange(count: Int): Boolean {
        val change = change ?: return false
        this.change = null
        caretAfterTyping = null
        val new = buffer.text.substring(change.start, change.start + count)
        val (prefix, suffix) = unchanged(change, new)
        val marks = newMarks(change, new, prefix, suffix)
        val at = change.start + prefix
        val inserted = new.substring(prefix, new.length - suffix)
        val removedEnd = change.old.length - suffix
        val kept = when {
            inserted == "\n" -> marksKeptOnSplit(change, prefix, removedEnd)
            // A deleted selection leaves its first letter's marks to what is typed next.
            inserted.isEmpty() && !change.selection.isCaret && change.selection == TextSelection(at, change.start + removedEnd) -> change.marksAfter(prefix)
            else -> null
        }
        buffer.setMarks(change.start, marks)
        if (changesBlocks(change, prefix, removedEnd, inserted)) {
            val keyboards = buffer.text.toString()
            // The word a correction takes the place of is gone already.
            val isSplit = if (change.corrects) changeBlocks(change, new, TextSelection(change.start), new, marks.getOrElse(prefix) { 0 })
            else changeBlocks(change, new, TextSelection(at, change.start + removedEnd), inserted, marks.getOrElse(prefix) { 0 })
            val caret = caretAfterTyping!!.start
            // Return that only took a block out of its list keeps no marks for the next letter.
            pending = kept?.takeIf { isSplit || inserted.isEmpty() }?.let { Pending(caret, it) }
            // The text is what the keyboard made it, so its caret is right too, wherever that is.
            if (buffer.text.contentEquals(keyboards) || buffer.text.contentEquals("$keyboards\n")) caretAfterTyping = null
            if (inserted.isNotEmpty() && '\n' !in inserted) runRules(caret - inserted.length, caret, isTyped = true)
            return true
        }
        // Each paragraph the change reached keeps its block.
        var start = change.region.at
        var block = change.firstBlock
        for (i in new.indices) if (buffer.endsParagraph(change.start + i)) {
            buffer.setBlock(start, change.start + i + 1, block)
            start = change.start + i + 1
            block = change.blockAfter.getValue(if (i < prefix) i else change.old.length - (new.length - i))
        }
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
        // A keyboard often sends the word it already sent. That is no edit, and no undo step.
        if (new == change.old && !change.corrects) return false

        pending = kept?.let { Pending(at, it) }
        if (change.corrects) history.corrected(change.selection, change.region, change.start, new)
        else history.typed(change.selection, change.region, change.start, change.old, new, change.charBefore)
        if (new.isEmpty() && change.selection.isCaret && change.blockAfter.isEmpty()) deleted = change
        // In the step just recorded, so one undo takes the word and its link back.
        links.afterInsert(at, at + inserted.length)
        addTrailingParagraph()
        // Not after a correction, nor while the keyboard may still change the word.
        val isTyped = inserted.isNotEmpty() && !change.corrects && (removedEnd == prefix || !change.selection.isCaret)
        if (inserted.isNotEmpty()) runRules(at, at + inserted.length, isTyped)
        return true
    }

    /** Whether a change is more than letters in one paragraph. A line end typed in code is a letter, but the third one leaves it. */
    private fun changesBlocks(change: Change, from: Int, to: Int, inserted: String): Boolean = when {
        (from until to).any(change::endsParagraph) || change.firstBlock is EditorBlock.Rule && inserted.isNotEmpty() -> true
        change.firstBlock is EditorBlock.Code -> leavesCode(change, inserted)
        else -> '\n' in inserted
    }

    private fun leavesCode(change: Change, inserted: String) =
        inserted == "\n" && change.isAtEnd && change.firstBlock is EditorBlock.Code && change.region.before.text.endsWith("\n\n")

    /** Makes a change that starts, joins or removes blocks again, as the web makes it: [inserted] over [range]. Returns whether there are more blocks now. */
    private fun changeBlocks(change: Change, new: String, range: TextSelection, inserted: String, marks: Int): Boolean {
        // The region is as long as the keyboard left it.
        val region = change.region
        val longer = new.length - if (change.corrects) 0 else change.old.length
        region.length += longer
        val reach = Reach(region.at, region.at, region)
        val before = region.before
        var rule: BlockRule? = null
        val outcome = outcome(reach, range) {
            if (inserted.isEmpty()) {
                replaceSelection()
                // Nothing is left of a note deleted whole, its heading and list neither.
                val isWhole = range.start == 0 && region.at + region.length == buffer.text.length && range.end == before.text.length
                if (isWhole && doc.leaves().size <= 1 && doc.contentSize <= 2 * at(selection.from).depth) clearNodes()
                return@outcome
            }
            if (inserted == "\n" && range.isCaret && change.blockAfter.isEmpty()) {
                if (leavesCode(change, inserted)) {
                    delete(this.selection.from - 2, this.selection.from)
                    exitCode()
                    return@outcome
                }
                val typed = range.start - region.at
                rule = BlockRule.matching(before.text.substring(0, typed) + "\n")?.takeIf { canRunRule(change.firstBlock, before.marks.getOrElse(maxOf(typed - 1, 0)) { 0 }) }
                    ?.takeIf { runRule(it, this.selection.from - typed) }
                if (rule != null) return@outcome
            }
            inserted.split('\n').forEachIndexed { i, line ->
                if (i > 0 && !breakInCode()) enter()
                if (line.isNotEmpty()) insert(line, marks)
            }
        } ?: Outcome(reach.text, change.selection)

        val isPlain = rule == null && ('\n' !in inserted || outcome.text.blocks.size > reach.text.blocks.size)
        if (change.corrects) {
            region.length -= longer
            history.corrected(change.selection, region, change.start, new)
        } else if (isPlain) {
            region.length -= longer
            history.typed(change.selection, region, change.start, change.old, new, change.charBefore)
        } else {
            history.begin(change.selection, region)
        }
        write(outcome, reach, null, EditorHistory.Region(region.at, region.length, before))
        if ('\n' in inserted && buffer.text.startsWith(inserted, range.start) && buffer.endsParagraph(range.start)) links.afterInsert(range.start, range.start + inserted.length)
        addTrailingParagraph()
        caretAfterTyping = outcome.selection
        if (rule != null) ruleEnd = outcome.selection.start
        return outcome.text.blocks.size > reach.text.blocks.size
    }

    /** Text over the selection, with these marks. */
    private fun TreeEdit.insert(text: String, marks: Int) {
        val from = selection.from
        replaceRange(from, selection.to, TreeSlice(listOf(TreeNode.text(text, IntArray(text.length) { if (text[it] == '\n') MarkBits.BREAK else marks })), 0, 0))
        if (selection.isNode || !selection.isCaret) selection = near(from + text.length)
    }

    /** Return in a code block, which only starts a line. */
    private fun TreeEdit.breakInCode(): Boolean {
        if (from.parent.kind != NodeKind.CODE || from.start() != to.start()) return false
        insert("\n", 0)
        return true
    }

    // Text that becomes something else

    /** Smart typography goes first, as on the web. But three dashes that come at once are a rule, not a dash after a hyphen. */
    private fun runRules(typed: Int, caret: Int, isTyped: Boolean) {
        if (caret - typed > 1 && runBlockRule(caret)) return
        if (!isTyped || !runTypography(typed, caret)) runBlockRule(caret)
    }

    /** Whether a [BlockRule] may run on the text of a paragraph: not in code or a rule, and not when the letter [beside] the caret is code. */
    private fun canRunRule(block: EditorBlock, beside: Int) = block.holdsMarks && beside and CODE == 0

    /** The marks of the letter before [caret], or at the start of its paragraph of the one after. */
    private fun besideCaret(start: Int, caret: Int): Int {
        val at = if (caret > start) caret - 1 else caret
        return if (at < buffer.text.length) buffer.marks(at, at + 1)[0] else 0
    }

    /** Runs the rule that the text before [caret], just typed, matches, as an undo step of its own. Returns whether there was one. */
    private fun runBlockRule(caret: Int): Boolean {
        // The longest text that matches is short, but for the spaces before a `>`.
        val near = maxOf(0, caret - BlockRule.LONGEST)
        val start = (caret - 1 downTo near).firstOrNull { buffer.text[it] == '\n' }?.plus(1) ?: near
        val rule = BlockRule.matching(buffer.text.substring(start, caret)) ?: return false
        if (start != buffer.paragraphStart(caret) || !canRunRule(buffer.block(start), besideCaret(start, caret))) return false
        val after = run(TextSelection(caret)) { runRule(rule, selection.from - (caret - start)) } ?: return false
        caretAfterTyping = after
        ruleEnd = after.start
        return true
    }

    private fun TreeEdit.runRule(rule: BlockRule, start: Int): Boolean = when (rule) {
        BlockRule.QUOTE -> quoteByRule(start)
        BlockRule.CODE -> codeByRule(start)
        BlockRule.RULE -> ruleByRule(start)
    }

    /** Smart typography on the text before [caret], typed from [typed] on, as an undo step of its own. Returns whether it did anything. */
    private fun runTypography(typed: Int, caret: Int): Boolean {
        if (!smartTypography || buffer.isComposing) return false
        val start = buffer.paragraphStart(caret)
        val from = maxOf(start, caret - TYPOGRAPHY_REACH)
        // The letter that was beside the caret, not the new one.
        val beside = if (typed > start) typed - 1 else caret
        if (!canRunRule(buffer.block(start), if (beside < buffer.text.length) buffer.marks(beside, beside + 1)[0] else 0)) return false
        val match = SmartTypography.match(buffer.text.substring(from, caret)) ?: return false
        val at = from + match.start
        val marks = buffer.marks(caret - 1, caret)[0]
        val block = buffer.block(start)
        val region = history.capture(caret, caret)
        history.begin(TextSelection(caret), region)
        region.length += match.text.length - (caret - at)
        buffer.replace(at, caret, match.text)
        buffer.setMarks(at, IntArray(match.text.length) { marks })
        buffer.setBlock(start, buffer.paragraphEnd(start), block)
        pending = null
        links.afterInsert(at, at + match.text.length)
        caretAfterTyping = TextSelection(at + match.text.length)
        ruleEnd = at + match.text.length
        return true
    }

    /**
     * How much of the start and the end of the changed text is the same as before. Where a new
     * letter repeats its neighbour, the letters alone do not say which one is new, so the caret
     * decides when it can: new letters go in at it, and Backspace takes the ones before it.
     */
    private fun unchanged(change: Change, new: String): Pair<Int, Int> {
        val old = change.old
        // A line typed over several paragraphs is new, whatever it has in common with them.
        if (!change.selection.isCaret && change.blockAfter.isNotEmpty() && change.selection == TextSelection(change.start, change.start + old.length)) return 0 to 0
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
    private fun marksKeptOnSplit(change: Change, prefix: Int, removedEnd: Int): Int? {
        val kept = pending?.takeIf { it.at == change.start + prefix }?.marks
            ?: if (change.marksBefore(removedEnd) == null) return null
            else change.marksBefore(prefix) ?: change.marksAfter(prefix) ?: 0
        return kept and MarkBits.LINK.inv()
    }

    // Keys

    /**
     * Backspace, before the host deletes anything. At the start of a block it is not a plain delete, but in a
     * paragraph after another with words in it, both outside every quote and list: a keyboard joins those itself.
     */
    fun backspace(selection: TextSelection): KeyResult {
        val at = selection.start
        if (!selection.isCaret) return KeyResult.Ordinary
        if (ruleEnd == at) return KeyResult.Undo
        if (buffer.paragraphStart(at) != at) return KeyResult.Ordinary
        val before = buffer.previousParagraph(at)
        if (before != null && before < at - 1 && buffer.block(before).isPlainText && buffer.block(at).isPlainText && !(buffer.contentEnd(at) == at && buffer.block(at) is EditorBlock.Heading)) return KeyResult.Ordinary
        return key(selection) { backspace() }
    }

    /** Delete, the key that takes what is after the caret, before the host deletes anything. */
    fun deleteForward(selection: TextSelection): KeyResult {
        val at = selection.start
        if (!selection.isCaret || buffer.contentEnd(at) != at) return KeyResult.Ordinary
        val start = buffer.paragraphStart(at)
        val next = buffer.nextParagraph(at)
        if (next == null && buffer.block(start) !is EditorBlock.Rule) return KeyResult.Ordinary
        if (next != null && start < at && buffer.block(start).isPlainText && buffer.block(next).isPlainText) return KeyResult.Ordinary
        return key(selection) { deleteForward() }
    }

    private val EditorBlock.isPlainText get() = places.isEmpty() && holdsMarks

    private inline fun key(selection: TextSelection, command: TreeEdit.() -> Unit): KeyResult {
        val reach = Reach(selection.start, selection.end)
        val outcome = outcome(reach, selection, command) ?: return KeyResult.Done(selection, isEdit = false)
        val isEdit = write(outcome, reach, selection)
        if (isEdit) {
            forgetTyping()
            pending = null
            addTrailingParagraph()
        }
        return KeyResult.Done(outcome.selection, isEdit)
    }

    // Commands

    /** What the next letter typed at this selection takes. */
    fun typingState(selection: TextSelection): TypingState {
        val block = buffer.block(buffer.paragraphStart(selection.start))
        if (selection.isCaret) return typingMarks(selection.start).let {
            TypingState(block, MarkBits.marks(it), buffer.links.href(it), block.isQuoted, block.align == NoteTextAlign.CENTER)
        }
        val blocks = selectedParagraphs(selection).map(buffer::block)
        val isCentred = blocks.all { it.align == NoteTextAlign.CENTER } && (blocks.size == 1 || isCentred(selection))
        return TypingState(block, MarkBits.marks(marksOn(selection)), links.activeIn(selection), blocks.all { it.isQuoted }, isCentred)
    }

    /** Whether all of a selection over several blocks is centred, as the web counts it ([isActive]). */
    private fun isCentred(selection: TextSelection): Boolean {
        val blocks = blocksOf(selection)
        val reach = Reach(blocks.start, blocks.end)
        return TreeEdit(reach.tree, reach.select(blocks)).isActive { it.align == NoteTextAlign.CENTER }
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
     * (Tiptap's `setNode`). Each stays where it is, if it can be this there. Otherwise they leave their lists and
     * quotes first. Returns whether anything changed.
     */
    fun setBlock(block: EditorBlock, selection: TextSelection): Boolean {
        val (kind, level) = kindOf(block)
        return run(blocksOf(selection)) { setNode(kind, level) } != null
    }

    private fun kindOf(block: EditorBlock): Pair<NodeKind, HeadingLevel?> = when (block) {
        is EditorBlock.Paragraph -> NodeKind.PARAGRAPH to null
        is EditorBlock.Heading -> NodeKind.HEADING to block.level
        is EditorBlock.Code -> NodeKind.CODE to null
        is EditorBlock.Item, is EditorBlock.Rule -> error("a list is toggleList, a rule insertRule")
    }

    /** The heading buttons: a heading, or a paragraph when all of the selection already is that heading. */
    fun toggleHeading(level: HeadingLevel, selection: TextSelection): Boolean = run(blocksOf(selection)) { toggleNode(NodeKind.HEADING, level) } != null

    /** The Code block button: each selected paragraph a code block of its own, or a paragraph when all of them are code. */
    fun toggleCode(selection: TextSelection): Boolean = run(blocksOf(selection)) { toggleNode(NodeKind.CODE) } != null

    /** The Quote button ([toggleQuote]). Returns whether anything changed. */
    fun toggleQuote(selection: TextSelection): Boolean = run(blocksOf(selection)) { toggleQuote() } != null

    /**
     * The Rule button (Tiptap's `setHorizontalRule`): a rule in place of the selection, or of the empty
     * paragraph the caret is in. At the start of a paragraph it goes before it, at the end after it,
     * and in the middle it splits it. When nothing follows it in its quote or item, an empty paragraph does.
     * Returns the new caret, after the rule, or null when nothing changed.
     */
    fun insertRule(selection: TextSelection): Int? = run(wholeCharacters(selection)) { insertRule() }?.start

    /** Gives the selected paragraphs and headings this alignment, or the usual one for null. Returns whether anything changed. */
    fun setAlign(align: NoteTextAlign?, selection: TextSelection): Boolean = run(blocksOf(selection)) { setAlign(align) } != null

    /** The Align center button: off when all of the selection is centred. */
    fun toggleCenter(selection: TextSelection): Boolean = setAlign(if (typingState(selection).isCentred) null else NoteTextAlign.CENTER, selection)

    /** Whether there is anything here to align. Code and a rule cannot be. */
    fun canAlign(selection: TextSelection): Boolean = selectedParagraphs(selection).any { buffer.block(it).holdsAlign }

    /** The bullet, number and checklist buttons ([toggleList]). Returns whether anything changed. */
    fun toggleList(kind: ListKind, selection: TextSelection): Boolean = run(blocksOf(selection)) { toggleList(kind) } != null

    /**
     * Ticks or unticks the box of the checklist item [at] is in, as a tap on the box does. [selection]
     * does not move. It is an edit: a save stores it, and undo takes it back in one step. Returns false,
     * with nothing changed, when [at] is in no such item.
     */
    fun toggleTask(at: Int, selection: TextSelection): Boolean {
        val (start, item) = taskAt(at) ?: return false
        forgetTyping()
        pending = null
        history.begin(selection, history.capture(start, start))
        buffer.setBlock(start, buffer.paragraphEnd(start), item.copy(checked = !item.checked))
        addTrailingParagraph()
        return true
    }

    /** The innermost checklist item the paragraph holding [at] is in, and where it starts. The paragraph can be a later one of the item. */
    fun taskAt(at: Int): Pair<Int, EditorBlock.Item>? {
        var start = buffer.paragraphStart(at)
        val places = buffer.block(start).places
        val list = places.lastOrNull { it is ListLevel && it.isTask } ?: return null
        while (true) {
            val item = buffer.block(start) as? EditorBlock.Item
            if (item?.list == list) return start to item
            start = buffer.previousParagraph(start) ?: return null
        }
    }

    /** Shift+Tab: the selected items go one level out ([liftItems]). Returns whether there were any. */
    fun liftItems(selection: TextSelection): Boolean = run(blocksOf(selection)) { liftItems() } != null

    /** Tab: the selected items go one level in ([sinkItems]). Returns whether they could. */
    fun sinkItems(selection: TextSelection): Boolean = run(blocksOf(selection)) { sinkItems() } != null

    /** Whether Tab would change anything here, for a toolbar. */
    fun canSinkItems(selection: TextSelection): Boolean = would(blocksOf(selection)) { sinkItems() }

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
        val block = buffer.block(start)
        val isInOne = buffer.contentEnd(at) >= range.end
        if (!block.holdsMarks && isInOne) return run(range) { exitCode() }?.start ?: at
        val keepsMarks = block.holdsMarks && (pending?.at == at || buffer.paragraphStart(range.end) < range.end)
        val marks = typingMarks(at)
        val caret: Int
        if (isInOne) {
            forgetTyping()
            val region = history.capture(at, range.end)
            history.begin(selection, region)
            region.length += 1 - (range.end - at)
            buffer.replace(at, range.end, "\n")
            buffer.setMarks(at, intArrayOf(MarkBits.BREAK))
            buffer.setBlock(start, buffer.paragraphEnd(start), block)
            caret = at + 1
        } else {
            caret = run(range) { insert("\n", 0) }?.start ?: return at
        }
        links.afterInsert(caret - 1, caret)
        addTrailingParagraph()
        pending = if (keepsMarks) Pending(caret, marks and MarkBits.LINK.inv()) else null
        return caret
    }

    /**
     * Pastes [slice] over the selection, as ProseMirror's `replaceSelection` does. Returns the selection to
     * set: the caret after the pasted text.
     *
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
        val length = buffer.text.length - (range.end - at)
        val caret = if (isInCode(at)) {
            run(range) { insert(slice.blocks.joinToString("\n") { it.text }, 0) }
        } else {
            val content = slice.tree(buffer.links).content
            run(range) { if (content.singleOrNull()?.kind == NodeKind.RULE) replaceSelectionWithRule() else replaceSelection(TreeSlice.open(content)) }
        } ?: return TextSelection(range.end)
        // An empty paragraph before the selection can go with it, so the text can be shorter than [at].
        val from = minOf(at, buffer.text.length)
        links.afterInsert(from, (at + buffer.text.length - length).coerceIn(from, buffer.text.length))
        return if (buffer.block(buffer.paragraphStart(caret.start)) is EditorBlock.Rule) TextSelection(buffer.nextParagraph(caret.start) ?: caret.start) else caret
    }

    /** The address a paste over [range] links it to (Tiptap's `pasteHandler`), or null for an ordinary paste. */
    private fun linkOver(range: TextSelection, slice: PasteSlice): String? {
        val text = slice.address?.takeIf { !range.isCaret } ?: return null
        val href = Linkify.find(text).firstOrNull { it.value == text }?.let(EditorLinks::addressOf) ?: return null
        val marks = buffer.marks(range.start, range.end)
        return href.takeIf { !isInCode(range.start) && marks.indices.any { !buffer.endsParagraph(range.start + it) && marks[it] and CODE == 0 } }
    }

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
            checked = taskAt(start)?.second?.checked == true,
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
        if (block is EditorBlock.Paragraph && block.places.isEmpty()) return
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

        /** No more text before the caret is looked at. */
        const val TYPOGRAPHY_REACH = 8

        /** The marks of a letter typed next to this character: a hard break passes on its marks, not that it is a break. */
        val Int.letters: Int get() = this and MarkBits.BREAK.inv()
    }
}
