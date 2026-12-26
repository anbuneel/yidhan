package com.yidhan.app.spike

import android.text.Editable
import android.text.Selection
import android.text.Spanned
import android.text.style.CharacterStyle
import android.text.style.SuggestionSpan

/**
 * Decides marks and blocks after every text change, whoever made it: a keyboard's composing
 * text, autocorrect, a spelling suggestion, a paste, a hardware key.
 *
 * Android moves spans by itself during a replace, and gets it wrong for an editor: a mark
 * wholly inside the replaced range is dropped even when its letters did not change. So this
 * keeps what was there before the change, compares the letters, and writes the marks back.
 * Whatever Android did to the spans in between does not matter.
 */
internal class EditRules(private val density: Float) {
    /** A mark switched on or off at a caret, waiting for the next letter typed there. */
    var pending: Pair<Int, Int>? = null

    private var start = 0
    private var old = ""
    private var oldMasks = IntArray(0)
    private var firstBlock = Block.PARAGRAPH
    /** The block that followed each newline of [old]. */
    private var blockAfter = emptyMap<Int, Block>()

    fun before(text: Editable, at: Int, count: Int) {
        start = at
        old = text.substring(at, at + count)
        oldMasks = text.masks(at, at + count)
        firstBlock = text.blockAt(at)
        blockAfter = old.indices.filter { old[it] == '\n' && oldMasks[it] and Mark.BREAK == 0 }
            .associateWith { text.blockSpanAt(at + it + 1)?.block ?: Block.PARAGRAPH }
    }

    fun after(text: Editable, count: Int) {
        val new = text.substring(start, start + count)
        val most = minOf(old.length, new.length)
        var prefix = old.commonPrefixWith(new).length
        var suffix = old.commonSuffixWith(new).length.coerceAtMost(most - prefix)
        // Never cut an emoji in half: its two halves would get different marks.
        if (prefix > 0 && new[prefix - 1].isHighSurrogate()) prefix--
        if (suffix > 0 && new[new.length - suffix].isLowSurrogate()) suffix--

        dropForeignStyles(text, count)
        val masks = newMasks(text, new, prefix, suffix)
        text.setMasks(start, masks)
        if (leftList(text, new, prefix, suffix)) return
        setBlocks(text, new, masks, prefix, suffix)
        addTrailingParagraph(text)
    }

    /** Letters that did not change keep their marks. New ones take the marks typed into. */
    private fun newMasks(text: Editable, new: String, prefix: Int, suffix: Int): IntArray {
        val at = start + prefix
        val replacing = old.length > prefix + suffix
        val waiting = pending?.takeIf { it.first == at && new.length > prefix + suffix }
        if (waiting != null) pending = null
        val typed = when {
            waiting != null -> waiting.second
            replacing -> oldMasks[prefix]
            else -> inheritedMask(text, at, new.length - suffix - prefix)
        } and Mark.BREAK.inv()
        return IntArray(new.length) {
            when {
                it < prefix -> oldMasks[it]
                it >= new.length - suffix -> oldMasks[old.length - (new.length - it)]
                new[it] == '\n' -> 0
                else -> typed
            }
        }
    }

    /** At a paragraph start, the letter after; anywhere else, the letter before. */
    private fun inheritedMask(text: Spanned, at: Int, inserted: Int): Int {
        val from = if (at == 0 || text[at - 1] == '\n') at + inserted else at - 1
        if (from >= text.length || text[from] == '\n') return 0
        // The letter before may be in the replaced range, whose spans Android has moved.
        return if (from in start until at) oldMasks[from - start] else text.masks(from, from + 1)[0]
    }

    /** A keyboard or a paste can bring its own bold. The note would show it and never save it. */
    private fun dropForeignStyles(text: Editable, count: Int) {
        for (span in text.getSpans(start, start + count, CharacterStyle::class.java)) {
            if (span is MarkSpan || span is BlockSpan || span is SuggestionSpan) continue
            if (text.getSpanFlags(span) and Spanned.SPAN_COMPOSING != 0) continue
            if (text.getSpanStart(span) >= start && text.getSpanEnd(span) <= start + count) text.removeSpan(span)
        }
    }

    /** Return in an empty item leaves the list instead of adding another empty item. */
    private fun leftList(text: Editable, new: String, prefix: Int, suffix: Int): Boolean {
        val at = start + prefix
        val onlyReturn = new.length == prefix + suffix + 1 && old.length == prefix + suffix && text[at] == '\n'
        if (!onlyReturn || !firstBlock.isList || text.paragraphStart(at) != at) return false
        if (at + 1 < text.length && !text.endsParagraph(at + 1)) return false
        text.delete(at, at + 1)
        text.setBlock(at, Block.PARAGRAPH)
        text.renumber(at)
        return true
    }

    private fun setBlocks(text: Editable, new: String, masks: IntArray, prefix: Int, suffix: Int) {
        // Android moves the block spans of replaced paragraphs to the end of the new text, so
        // they can land inside a paragraph, or after its last letter.
        for (span in text.getSpans(start, start + new.length, BlockSpan::class.java)) {
            val from = text.getSpanStart(span)
            if (text.paragraphStart(from) != from) text.removeSpan(span)
        }
        var block = firstBlock
        text.setBlock(text.paragraphStart(start), block)
        for (i in new.indices) {
            if (new[i] != '\n' || masks[i] and Mark.BREAK != 0) continue
            val next = start + i + 1
            block = when {
                i < prefix -> blockAfter[i] ?: block
                i >= new.length - suffix -> blockAfter[old.length - (new.length - i)] ?: block
                // Return at the end of a heading starts a paragraph.
                block == Block.HEADING && (next == text.length || text.endsParagraph(next)) -> Block.PARAGRAPH
                else -> block
            }
            text.setBlock(next, block)
        }
        text.renumber(start)
    }

    /**
     * Android gives an empty last line no paragraph spans, so an empty last item would have no
     * marker or indent (Layout.getParagraphSpans). A list or heading at the end gets an empty
     * paragraph after it, as Tiptap's TrailingNode does. On an edit only, never on load.
     */
    fun addTrailingParagraph(text: Editable) {
        val last = text.paragraphStart(text.length)
        if (text.blockSpanAt(last)?.block.let { it == null || it == Block.PARAGRAPH }) return
        val from = Selection.getSelectionStart(text)
        val to = Selection.getSelectionEnd(text)
        text.append("\n")
        // The caret is at the end too, and an insert there pushes it along.
        if (from >= 0) Selection.setSelection(text, from, to)
        text.setBlock(last, text.blockSpanAt(last)!!.block)
        text.setBlock(text.length, Block.PARAGRAPH)
    }

    /** Puts exactly one block span on the paragraph that starts at [from]. */
    fun Editable.setBlock(from: Int, block: Block) {
        val end = paragraphEnd(from)
        val spans = getSpans(from, end, BlockSpan::class.java)
            .filter { getSpanStart(it) in from until maxOf(end, from + 1) }
        val keep = spans.firstOrNull { it.block == block }
        spans.forEach { if (it !== keep) removeSpan(it) }
        if (keep != null && getSpanStart(keep) == from && getSpanEnd(keep) == end) return
        // Fixed at both ends, and allowed to be empty: an EXCLUSIVE_EXCLUSIVE span is not.
        setSpan(keep ?: BlockSpan(block, density), from, end, Spanned.SPAN_INCLUSIVE_EXCLUSIVE)
    }

    /** Renumbers from the numbered run holding [at], or starting just after it, to its end. */
    fun Editable.renumber(at: Int) {
        var from = paragraphStart(at)
        while (from > 0) {
            val previous = paragraphStart(from - 1)
            if (blockSpanAt(previous)?.block != Block.ORDERED) break
            from = previous
        }
        var ordinal = 0
        var plain = 0
        while (true) {
            val span = blockSpanAt(from)
            if (span?.block == Block.ORDERED) {
                ordinal++
                if (span.ordinal != ordinal) {
                    span.ordinal = ordinal
                    // Setting it again makes the layout draw the new number.
                    setSpan(span, from, getSpanEnd(span), Spanned.SPAN_INCLUSIVE_EXCLUSIVE)
                }
            } else {
                ordinal = 0
                if (++plain > 1 && from > at) return
            }
            val next = paragraphEnd(from)
            if (next == from || (next == length && !endsParagraph(next - 1))) return
            from = next
        }
    }
}
