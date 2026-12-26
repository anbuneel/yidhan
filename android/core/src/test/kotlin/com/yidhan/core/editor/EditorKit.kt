package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.NoteHtmlSerializer
import kotlin.random.Random

/**
 * Text in memory. A change made by [type] leaves the marks and blocks it touched in disorder,
 * as Android does, so a rule that forgets to write one back fails.
 */
internal class TestBuffer : EditorBuffer {
    override val text = StringBuilder()
    override var isComposing = false

    /** Where Android would have the caret after the engine changed text around it. */
    var caret = 0
    override val links = LinkTable()
    private val marks = mutableListOf<Int>()
    private val blocks = sortedMapOf<Int, EditorBlock>()
    private val noise = Random(7)

    override fun marks(from: Int, to: Int) = marks.subList(from, to).toIntArray()
    override fun setMarks(from: Int, marks: IntArray) = marks.forEachIndexed { i, mask -> this.marks[from + i] = mask }
    override fun block(start: Int) = blocks[start] ?: error("no block at $start in ${blocks.keys}")

    override fun setBlock(start: Int, end: Int, block: EditorBlock) {
        val terminated = end > start && endsParagraph(end - 1)
        blocks.keys.filter { it > start && if (terminated) it < end else it <= end }.forEach(blocks::remove)
        blocks[start] = block
    }

    override fun replace(from: Int, to: Int, with: String) {
        if (caret > from) caret = if (caret >= to) caret + with.length - (to - from) else from
        text.replace(from, to, with)
        repeat(to - from) { marks.removeAt(from) }
        // No break bit: a new "\n" must read as a paragraph's end until the engine says otherwise.
        repeat(with.length) { marks.add(from, if (with[it] == '\n') 0 else noise.nextInt(1 shl EditableMark.entries.size)) }
        val old = blocks.toMap()
        blocks.clear()
        for ((at, block) in old) blocks[if (at >= to && at > from) at + with.length - (to - from) else minOf(at, from)] = block
    }

    override fun show(content: EditorText) {
        text.replace(0, text.length, content.text)
        marks.clear()
        marks += content.marks.toList()
        blocks.clear()
        paragraphStarts(0, text.length).forEachIndexed { i, start -> blocks[start] = content.blocks[i] }
    }

    /** The starts that hold a block must be the paragraphs' starts, no more and no fewer, and the lists a tree, each in one piece. */
    fun checkBlocks() {
        check(blocks.keys.toList() == paragraphStarts(0, text.length)) { "blocks at ${blocks.keys} in \"$text\"" }
        var open = emptyList<ListLevel>()
        val closed = mutableSetOf<Int>()
        var quotes = emptyList<Int>()
        val ends = blocks.keys.drop(1).map { it - 1 } + text.length
        for ((block, start, end) in blocks.entries.zip(ends) { (start, block), end -> Triple(block, start, end) }) {
            val kept = quotes.shared(block.quotes)
            closed += quotes.drop(kept)
            check(block.quotes.drop(kept).none { it in closed }) { "a quote in two parts: ${blocks.values}" }
            if (quotes != block.quotes) {
                closed += open.map { it.list }
                open = emptyList()
            }
            quotes = block.quotes
            if (block is EditorBlock.Rule) check(start == end) { "a rule with text: \"$text\"" }
            if (block is EditorBlock.Code) check(marks.subList(start, end).all { it and MarkBits.BREAK.inv() == 0 }) { "code with marks" }
            val path = (block as? EditorBlock.Item)?.path.orEmpty()
            val shared = open.zip(path).takeWhile { (a, b) -> a == b }.size
            closed += open.drop(shared).map { it.list }
            check(path.drop(shared).none { it.list in closed }) { "a list in two parts: ${blocks.values}" }
            check(path.size <= shared + 1) { "an item with no item around it: ${blocks.values}" }
            open = path
        }
    }
}

/** A keyboard and a caret over the engine. */
internal class Typist(html: String, serializeForSave: (EditableDocument) -> String = NoteHtmlSerializer::serializeForSave) {
    val buffer = TestBuffer()
    val session = EditorSession(note(html), buffer, serializeForSave)
    val engine = session.engine
    var selection = TextSelection(0)
        private set

    val html get() = NoteHtmlSerializer.serialize(engine.document)

    fun at(caret: Int) = select(caret, caret)

    fun select(from: Int, to: Int) = apply {
        selection = TextSelection(from, to)
        engine.caretMoved(from)
    }

    /** Puts the caret before the first [text]. */
    fun before(text: String) = at(buffer.text.indexOf(text).also { check(it >= 0) })
    fun after(text: String) = at(buffer.text.indexOf(text).also { check(it >= 0) } + text.length)

    /** Replaces a range the way a keyboard does. */
    fun change(from: Int, to: Int, with: String) = apply {
        engine.willChange(from, to - from, selection)
        buffer.replace(from, to, with)
        buffer.caret = from + with.length
        engine.didChange(with.length)
        at(buffer.caret)
        buffer.checkBlocks()
    }

    /** Letter by letter. The first one replaces the selection. */
    fun type(text: String) = apply { for (c in text) change(selection.start, selection.end, "$c") }

    /** The key as the app sends it: to the engine first, then as an ordinary delete. */
    fun backspace() = apply {
        buffer.caret = selection.start
        when (engine.backspace(selection)) {
            KeyResult.ORDINARY -> if (!selection.isCaret) change(selection.start, selection.end, "")
            else if (selection.start > 0) change(selection.start - lengthBefore(selection.start), selection.start, "")
            KeyResult.UNDO -> undo()
            else -> at(buffer.caret)
        }
        buffer.checkBlocks()
    }

    fun deleteForward() = apply {
        val at = selection.start
        when (engine.deleteForward(selection)) {
            KeyResult.ORDINARY -> if (!selection.isCaret) change(at, selection.end, "")
            else if (at < buffer.text.length) change(at, at + if (buffer.text[at].isHighSurrogate()) 2 else 1, "").at(at)
            KeyResult.EDITED, KeyResult.UNDO -> at(at)
            KeyResult.NEXT_PARAGRAPH -> at(at + 1)
        }
        buffer.checkBlocks()
    }

    private fun lengthBefore(at: Int) = if (buffer.text[at - 1].isLowSurrogate()) 2 else 1

    fun paste(html: String? = null, text: String? = null) = apply {
        engine.paste(PasteSlice.of(html, text, engine.pasteMarks(selection)), selection).let { select(it.start, it.end) }
        buffer.checkBlocks()
    }

    fun run(command: EditorEngine.() -> Unit) = apply {
        engine.command()
        buffer.checkBlocks()
    }

    /** Copies what is selected, and pastes it at [to] in [into]. */
    fun copyTo(into: Typist, from: Int, to: Int = from) = engine.copy(selection)!!.let { into.select(from, to).paste(it.html, it.text) }

    /** The Link dialog: this address, or null to remove the link. */
    fun link(address: String?) = apply {
        val target = engine.linkTarget(selection)
        (if (address == null) engine.removeLink(target) else engine.applyLink(address, target)).let { select(it.start, it.end) }
        buffer.checkBlocks()
    }

    fun hardBreak() = apply { at(engine.insertHardBreak(selection)); buffer.checkBlocks() }
    fun undo() = apply { engine.undo(selection)?.let { select(it.start, it.end) }; buffer.checkBlocks() }
    fun redo() = apply { engine.redo(selection)?.let { select(it.start, it.end) }; buffer.checkBlocks() }

    companion object {
        fun note(html: String) = (openNote(html) as? NoteOpening.Editable ?: error("does not open: $html")).note
    }
}
