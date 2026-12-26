package com.yidhan.core.library

import com.yidhan.core.crypto.NoteText
import com.yidhan.core.notehtml.Blockquote
import com.yidhan.core.notehtml.BulletList
import com.yidhan.core.notehtml.CodeBlock
import com.yidhan.core.notehtml.Container
import com.yidhan.core.notehtml.Heading
import com.yidhan.core.notehtml.HorizontalRule
import com.yidhan.core.notehtml.InlineRun
import com.yidhan.core.notehtml.LooseInline
import com.yidhan.core.notehtml.NoteBlock
import com.yidhan.core.notehtml.NoteHtmlParser
import com.yidhan.core.notehtml.OrderedList
import com.yidhan.core.notehtml.Paragraph
import com.yidhan.core.notehtml.TaskList
import java.text.BreakIterator

/**
 * The title and text a card shows (`NotePreview.swift`), after the web's `useNotePreview` and
 * `noteFirstLine.ts`. Both are plain text, and nothing here is written to the note.
 *
 * A note with no title shows the first line of its body as its title, and [text] starts at the
 * second. [text] has one block per line, with a mark before each list item.
 */
data class NotePreview(
    /** Never empty. */
    val title: String,
    /** May be empty. */
    val text: String,
) {
    /** Never prints the note. */
    override fun toString() = "NotePreview"

    companion object {
        const val UNTITLED = "Untitled"
        const val NO_CONTENT = "No content"
        const val FIRST_LINE_MAX = 80

        /** A card shows five lines at most; this fills them. */
        const val TEXT_MAX = 400
        const val TEXT_MAX_LINES = 8

        /** A card needs a long note's first lines only, so only this much of it is parsed. */
        private const val PARSED_MAX = 20_000

        private val whitespace = Regex("[\\s\\p{Z}]+")

        fun of(note: NoteText): NotePreview {
            val lines = lines(note.content)
            val isUntitled = note.title.isEmpty()
            val title = if (isUntitled) lines.firstOrNull()?.let { firstLine(it.text) } ?: UNTITLED else note.title
            val body = (if (isUntitled) lines.drop(1) else lines).take(TEXT_MAX_LINES).joinToString("\n") { it.marked }
            return NotePreview(
                title,
                text = when {
                    // Only a first line, and it is the title already.
                    body.isEmpty() && isUntitled && lines.isNotEmpty() -> ""
                    body.isEmpty() -> NO_CONTENT
                    body.length > TEXT_MAX -> cut(body, TEXT_MAX).trimEnd() + "..."
                    else -> body
                },
            )
        }

        private class Line(val text: String, val mark: String? = null) {
            val marked get() = if (mark == null) text else "$mark $text"
        }

        private fun lines(content: String): List<Line> =
            NoteHtmlParser.parse(content.take(PARSED_MAX)).blocks.flatMap(::linesOf)

        /** The block's lines, whitespace collapsed and empty ones dropped. */
        private fun linesOf(block: NoteBlock): List<Line> = when (block) {
            is Paragraph -> textLines(InlineRun.plainText(block.content))
            is Heading -> textLines(InlineRun.plainText(block.content))
            is LooseInline -> textLines(InlineRun.plainText(block.content))
            is CodeBlock -> textLines(block.text)
            is Blockquote -> block.blocks.flatMap(::linesOf)
            is Container -> block.blocks.flatMap(::linesOf)
            is BulletList -> block.items.flatMap { itemLines(it.blocks, "•") }
            // From 1, as the reader numbers: the web sanitizer drops `start`.
            is OrderedList -> block.items.flatMapIndexed { index, item -> itemLines(item.blocks, "${index + 1}.") }
            is TaskList -> block.items.flatMap { itemLines(it.blocks, "•") }
            is HorizontalRule -> emptyList()
        }

        private fun textLines(text: String): List<Line> = text.split('\n').mapNotNull { line ->
            line.replace(whitespace, " ").trim().takeIf(String::isNotEmpty)?.let { Line(it) }
        }

        /** Marks the item's first line, unless a list inside the item starts it. */
        private fun itemLines(blocks: List<NoteBlock>, mark: String): List<Line> =
            blocks.flatMap(::linesOf).mapIndexed { index, line -> if (index == 0 && line.mark == null) Line(line.text, mark) else line }

        /** `capLength` in `noteFirstLine.ts`: a long line is cut at a word end. */
        private fun firstLine(text: String): String {
            if (text.length <= FIRST_LINE_MAX) return text
            val cut = cut(text, FIRST_LINE_MAX)
            val lastSpace = cut.lastIndexOf(' ')
            val wordEnd = if (lastSpace > FIRST_LINE_MAX / 2) cut.take(lastSpace) else cut
            return wordEnd.trimEnd { it.isWhitespace() || it in ".,;:!?-" } + "…"
        }

        /** At most [limit] UTF-16 units, as the web counts, and never half an emoji. */
        private fun cut(text: String, limit: Int): String {
            val characters = BreakIterator.getCharacterInstance().apply { setText(text) }
            return text.take(if (characters.isBoundary(limit)) limit else characters.preceding(limit))
        }
    }
}
