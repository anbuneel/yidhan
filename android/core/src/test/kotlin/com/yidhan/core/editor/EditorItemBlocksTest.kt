package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_LIST_DEPTH
import com.yidhan.core.notehtml.NoteHtmlSerializer
import com.yidhan.core.notehtml.NoteTextAlign
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Items of several blocks, alignment and smart typography, where `EditorListCorpusTest` does not reach. */
class EditorItemBlocksTest {
    private val centred = "<p style=\"text-align: center;\">"
    private val item = "<ul><li><p>a</p><p>b</p></li></ul><p></p>"

    // Where nothing must happen

    @Test
    fun `smart typography does not run on a paste, a correction, a composing word, code, or text already there`() {
        assertEquals("<p>--</p>", Typist("<p></p>").paste(text = "--").html)
        assertEquals("<p>\"a\"</p>", Typist("<p></p>").paste(html = "<p>\"a\"</p>").html)
        // The web looks at the letter beside the caret, not at the mark that is switched on: the first one turns.
        assertEquals("<p><code>“--</code></p>", Typist("<p></p>").run { toggleMark(EditableMark.CODE, TextSelection(0)) }.type("\"--").html)
        // Right after code, with code switched off.
        assertEquals("<p><code>a</code>\"</p>", Typist("<p><code>a</code></p>").at(1).run { toggleMark(EditableMark.CODE, TextSelection(1)) }.type("\"").html)
        assertEquals("<pre><code>--</code></pre><p></p>", Typist("<pre><code></code></pre><p></p>").type("--").html)
        // Only what is before the caret, and only as it is typed.
        assertEquals("<p>-a-</p>", Typist("<p>a-</p>").type("-").html)
        assertEquals("<p>--</p>", Typist("<p>--a</p>").at(3).backspace().html)
        assertEquals("<p>..</p>", Typist("<p></p>").type("..").html)
        assertEquals("<p>.<br>..</p>", Typist("<p>.</p>").at(1).hardBreak().type("..").html)

        val composing = Typist("<p></p>")
        composing.buffer.isComposing = true
        composing.type("it'")
        composing.buffer.isComposing = false
        assertEquals("<p>it'</p>", composing.html)

        // The keyboard puts a corrected word in the place of the one it deleted.
        val corrected = Typist("<p>dont</p>").at(4).change(0, 4, "")
        corrected.engine.correctDeleted()
        assertEquals("<p>don'</p>", corrected.change(0, 0, "don'").html)

        val off = Typist("<p></p>")
        off.engine.smartTypography = false
        assertEquals("<p>\"--...</p>", off.type("\"--...").html)
    }

    @Test
    fun `backspace takes back what was typed only right after it`() {
        fun typed() = Typist("<p>a</p>").at(1).type("--")
        assertEquals("<p>a—</p>", typed().html)
        assertEquals("<p>a--</p>", typed().backspace().html)
        assertEquals("<p>a-</p>", typed().backspace().backspace().html)
        assertEquals("<p>a</p>", typed().at(0).at(2).backspace().html)
        assertEquals("<p>a—</p>", typed().type("b").backspace().html)
        // One undo for the dash, and one for what was typed.
        assertEquals("<p>a--</p>", typed().undo().html)
        assertEquals("<p>a</p>", typed().undo().undo().html)
        assertEquals("<p>a—</p>", typed().undo().redo().html)
    }

    @Test
    fun `an alignment changes nothing in code, on a rule, or when it is there already`() {
        for (html in listOf("<pre><code>a</code></pre><p></p>", "<hr><p>b</p>", "${centred}a</p>")) {
            val typist = Typist(html)
            assertFalse(typist.engine.setAlign(NoteTextAlign.CENTER, TextSelection(0)), html)
            assertFalse(typist.engine.canUndo)
            assertEquals(EditorSave.Unchanged, typist.session.takeSave())
        }
        assertFalse(Typist("<p>a</p>").engine.setAlign(null, TextSelection(0)))
        assertFalse(Typist("<hr><p></p>").engine.canAlign(TextSelection(0)))
        // The code between two paragraphs stays as it is.
        assertEquals("${centred}a</p><pre><code>b</code></pre>${centred}c</p>", Typist("<p>a</p><pre><code>b</code></pre><p>c</p>").run { toggleCenter(TextSelection(0, 5)) }.html)
        // A selection up to the start of a paragraph does not touch it.
        assertEquals("${centred}a</p><p>b</p>", Typist("<p>a</p><p>b</p>").run { toggleCenter(TextSelection(0, 2)) }.html)
    }

    // What the keys and commands do

    @Test
    fun `the centre button is on where the web's is`() {
        val typist = Typist("${centred}a</p>${centred}b</p><p>c</p><ul><li>${centred}d</p></li><li>${centred}e</p></li></ul><p></p>")
        fun isOn(from: Int, to: Int = from) = typist.engine.typingState(TextSelection(from, to)).isCentred
        assertTrue(isOn(0) && isOn(1) && isOn(6))
        assertTrue(isOn(0, 3))
        assertFalse(isOn(4) || isOn(0, 5))
        assertFalse(isOn(6, 9), "the places between two items are not centred")
    }

    @Test
    fun `each command in an item is one step to undo, and the caret stays with its words`() {
        val commands = listOf<Pair<(EditorEngine, TextSelection) -> Boolean, String>>(
            { engine: EditorEngine, s: TextSelection -> engine.toggleQuote(s) } to "<ul><li><p>a</p><blockquote><p>b</p></blockquote></li></ul><p></p>",
            { engine: EditorEngine, s: TextSelection -> engine.toggleCode(s) } to "<ul><li><p>a</p><pre><code>b</code></pre></li></ul><p></p>",
            { engine: EditorEngine, s: TextSelection -> engine.toggleHeading(HeadingLevel.TWO, s) } to "<ul><li><p>a</p><h2>b</h2></li></ul><p></p>",
            { engine: EditorEngine, s: TextSelection -> engine.toggleCenter(s) } to "<ul><li><p>a</p>${centred}b</p></li></ul><p></p>",
            { engine: EditorEngine, s: TextSelection -> engine.toggleList(ListKind.ORDERED, s) } to "<ol><li><p>a</p><p>b</p></li></ol><p></p>",
            { engine: EditorEngine, s: TextSelection -> engine.liftItems(s) } to "<p>a</p><p>b</p><p></p>",
        )
        for ((command, result) in commands) {
            val typist = Typist(item).at(3)
            assertTrue(command(typist.engine, TextSelection(3)))
            assertEquals(result, typist.html)
            assertEquals("b", typist.buffer.text.substring(2, 3))
            assertEquals(item, typist.undo().html)
            assertFalse(typist.engine.canUndo)
            assertEquals(result, typist.redo().html)
        }
    }

    @Test
    fun `tab puts the paragraph after a list in its last item, and only from its start`() {
        val html = "<ul><li><p>a</p></li></ul><p>b</p>"
        assertFalse(Typist(html).engine.sinkItems(TextSelection(3)))
        assertEquals(item, Typist(html).run { sinkItems(TextSelection(2)) }.html)
        assertTrue(Typist(html).engine.canSinkItems(TextSelection(2)))
        assertEquals("<ul><li><p>a</p><pre><code>b</code></pre></li></ul><p></p>", Typist("<ul><li><p>a</p></li></ul><pre><code>b</code></pre><p></p>").run { sinkItems(TextSelection(2)) }.html)
    }

    @Test
    fun `a box is ticked from any paragraph of its item`() {
        val html = "<ul data-type=\"taskList\">${NoteHtmlSerializer.taskItemOpen(false)}<p>a</p><blockquote><p>b</p></blockquote></div></li></ul><p>c</p>"
        val typist = Typist(html)
        assertEquals(0, typist.engine.taskAt(2)?.first)
        assertNull(typist.engine.taskAt(4))
        assertEquals(html.replace(NoteHtmlSerializer.taskItemOpen(false), NoteHtmlSerializer.taskItemOpen(true)), typist.run { toggleTask(2, TextSelection(2)) }.html)
    }

    // Copy and paste

    @Test
    fun `a copy keeps what is in an item, and starts an item with the paragraph it starts in`() {
        val html = "<ul><li><p>a</p><p>b</p><blockquote><p>c</p></blockquote></li><li><p>d</p><hr></li></ul><p>e</p>"
        assertEquals(html, Typist(html).let { it.select(0, it.buffer.text.length).copyTo(Typist("<p></p>"), 0) }.html)
        // From the second paragraph on.
        assertEquals("<ul><li><p>b</p><blockquote><p>c</p></blockquote></li><li><p>d</p></li></ul><p></p>", Typist(html).select(2, 7).copyTo(Typist("<p></p>"), 0).html)
        assertEquals("<p>xby</p>", Typist(html).select(2, 3).copyTo(Typist("<p>xy</p>"), 1).html)
        // What starts in a quote or in code in an item leaves the list, which nothing copied shows.
        assertEquals("<blockquote><p>c</p></blockquote><ul><li><p>d</p></li></ul><p></p>", Typist(html).select(4, 7).copyTo(Typist("<p></p>"), 0).html)
    }

    @Test
    fun `a paste that would nest too deep changes nothing`() {
        val deep = "${"<ul><li><p>a</p>".repeat(MAX_LIST_DEPTH)}${"</li></ul>".repeat(MAX_LIST_DEPTH)}<p></p>"
        val typist = Typist(deep).at(2 * MAX_LIST_DEPTH - 1)
        assertEquals(deep, typist.paste(html = "<p>b</p><ul><li>c</li></ul>").html)
        assertFalse(typist.engine.canUndo)
    }

    /** Any HTML at all, as pages have it: tags in places the schema does not allow, and never closed. */
    @Test
    fun `no pasted HTML breaks the note`() {
        val tags = listOf("p", "h1", "ul", "ul data-type=\"taskList\"", "ol", "li", "li data-checked=\"true\"", "blockquote", "pre", "div", "b", "table", "td", "p style=\"text-align:right\"")
        for (seed in 1..3000) {
            val random = Random(seed)
            val html = List(random.nextInt(1, 14)) {
                when (random.nextInt(7)) {
                    0, 1 -> "x${random.nextInt(9)}"
                    2 -> "</${tags.random(random).substringBefore(' ')}>"
                    3 -> listOf("<hr>", "<br>", " ", "<img>").random(random)
                    else -> "<${tags.random(random)}>"
                }
            }.joinToString("")
            val into = NOTES[seed % NOTES.size]
            val typist = Typist(into)
            val a = random.nextInt(typist.buffer.text.length + 1)
            val b = random.nextInt(typist.buffer.text.length + 1)
            val pasted = try { typist.select(minOf(a, b), maxOf(a, b)).paste(html = html) } catch (e: IllegalStateException) { throw AssertionError("$seed: $html", e) }
            assertTrue(openNote(NoteHtmlSerializer.serializeForSave(typist.engine.document)) is NoteOpening.Editable, "$seed: $html")
            for (word in Regex("x\\d").findAll(html)) if ("<pre>" !in into) assertTrue(word.value in pasted.buffer.text, "$seed: $html lost ${word.value}: ${pasted.html}")
            if (typist.engine.canUndo) assertEquals(into, typist.undo().html, "$seed: $html")
        }
    }

    // Anything at all

    @Test
    fun `any keys, commands, copies and pastes in any order leave a note that opens, and undo to the first one`() {
        for (seed in 1..400) {
            val random = Random(seed)
            val html = NOTES[seed % NOTES.size]
            val typist = Typist(html)
            repeat(30) { step ->
                val length = typist.buffer.text.length
                val a = random.nextInt(length + 1)
                val b = if (random.nextInt(3) > 0) a else random.nextInt(length + 1)
                typist.select(minOf(a, b), maxOf(a, b))
                val selection = typist.selection
                when (random.nextInt(18)) {
                    0, 1 -> typist.backspace()
                    2, 3 -> typist.deleteForward()
                    4, 5 -> typist.type("\n")
                    6 -> typist.type(listOf("x", "\"", "--", "...", "> ", "---", "``` ").random(random))
                    7 -> typist.run { toggleList(ListKind.entries.random(random), selection) }
                    8 -> typist.run { liftItems(selection) }
                    9 -> typist.run { sinkItems(selection) }
                    10 -> typist.run { toggleHeading(HeadingLevel.entries.random(random), selection) }
                    11 -> typist.run { setAlign((NoteTextAlign.entries + null).random(random), selection) }
                    12 -> typist.run { toggleQuote(selection) }
                    13 -> typist.run { toggleCode(selection) }
                    14 -> typist.engine.insertRule(selection)?.let(typist::at)
                    15 -> typist.hardBreak()
                    16 -> if (!selection.isCaret) typist.copyTo(typist, random.nextInt(length + 1))
                    else -> typist.paste(html = NOTES.random(random))
                }
                val saved = NoteHtmlSerializer.serializeForSave(typist.engine.document)
                assertTrue(openNote(saved) is NoteOpening.Editable, "seed $seed step $step: $saved")
            }
            val last = typist.html
            var steps = 0
            while (typist.engine.canUndo) {
                typist.undo()
                steps++
            }
            assertEquals(html, typist.html, "seed $seed undone")
            // Backspace right after a marker leaves the marker's step to redo.
            repeat(steps) { typist.redo() }
            assertEquals(last, typist.html, "seed $seed redone")
        }
    }

    private companion object {
        val NOTES = listOf(
            "<ul><li><p>a</p><p style=\"text-align: center;\">bc</p><ol><li><p>d</p><hr></li><li><p></p></li></ol><p>e</p></li><li><p><strong>f</strong></p></li></ul><p></p>",
            "<blockquote><p>a</p><ul><li><p>b</p><blockquote><p>c</p><hr><ul><li><p>d</p></li></ul></blockquote><pre><code>e\nf</code></pre></li></ul></blockquote><h2>g</h2><p></p>",
            "<ul data-type=\"taskList\">${NoteHtmlSerializer.taskItemOpen(true)}<p>a</p><h3>b</h3><ul><li><p>c</p></li></ul><p>d</p></div></li>${NoteHtmlSerializer.taskItemOpen(false)}<p></p></div></li></ul><p>e</p>",
            "<p style=\"text-align: right;\">a</p><hr><ol><li><p></p><p></p></li></ol><blockquote><blockquote><p>b</p></blockquote></blockquote><p>c<br>d</p>",
        )
    }
}
