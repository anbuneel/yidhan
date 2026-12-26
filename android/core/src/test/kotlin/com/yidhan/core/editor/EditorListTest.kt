package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind.BULLET
import com.yidhan.core.notehtml.ListKind.ORDERED
import com.yidhan.core.notehtml.NoteHtmlSerializer
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** What `EditorListCorpusTest` does not reach: where list rules must not fire, undo, and anything at all. */
class EditorListTest {
    private fun ul(vararg items: String) = items.joinToString("", "<ul>", "</ul>") { "<li><p>$it</p></li>" }
    private fun ol(vararg items: String) = items.joinToString("", "<ol>", "</ol>") { "<li><p>$it</p></li>" }

    @Test
    fun `backspace and delete away from a list's edge are left to the keyboard`() {
        fun engine(html: String) = Typist(html).engine
        val list = engine("<p>x</p>${ul("ab", "cd")}<p></p>")
        assertEquals(KeyResult.ORDINARY, list.backspace(TextSelection(3)), "inside an item")
        assertEquals(KeyResult.ORDINARY, list.backspace(TextSelection(2, 4)), "a selection from an item's start")
        assertEquals(KeyResult.ORDINARY, list.backspace(TextSelection(8)), "the paragraph after a list")
        assertEquals(KeyResult.ORDINARY, list.deleteForward(TextSelection(3)), "inside an item")
        assertEquals(KeyResult.ORDINARY, list.deleteForward(TextSelection(4)), "between two items")
        assertEquals(KeyResult.ORDINARY, list.deleteForward(TextSelection(1, 3)), "a selection")
        assertFalse(list.canUndo)
        assertEquals(KeyResult.ORDINARY, engine("<p>a</p>").deleteForward(TextSelection(1)), "the end of the note")
        // A hard break at the start of an item's second line is not the item's start.
        assertEquals(KeyResult.ORDINARY, engine(ul("a<br>b")).backspace(TextSelection(2)))
    }

    @Test
    fun `return in an empty paragraph or heading, or over an emptied item, does not leave a list`() {
        assertEquals("<p></p><p></p>", Typist("<p></p>").type("\n").html)
        assertEquals("${ul("", "")}<p></p>", Typist("${ul("ab")}<p></p>").select(0, 2).type("\n").html)
        assertEquals("${ul("<br>", "")}<p></p>", Typist("${ul("<br>")}<p></p>").at(1).type("\n").html)
    }

    @Test
    fun `a list command does not touch the lists beside a paragraph it leaves alone`() {
        val typist = Typist("${ul("a")}${ul("b")}<p>c</p><p></p>")
        typist.at(4).run { toggleList(ORDERED, selection = TextSelection(4)) }
        assertEquals("${ul("a")}${ul("b")}${ol("c")}<p></p>", typist.html)
        assertFalse(typist.engine.liftItems(TextSelection(6)))
    }

    @Test
    fun `undo and redo bring back a split list as one list`() {
        val html = "${ol("a", "", "c", "d")}<p>z</p>"
        val typist = Typist(html).at(2).type("\n")
        val split = "${ol("a")}<p></p>${ol("c", "d")}<p>z</p>"
        assertEquals(split, typist.html)
        assertEquals(html, typist.undo().html)
        assertEquals(EditorSave.Unchanged, typist.session.takeSave())
        assertEquals(split, typist.redo().html)
        // The two halves stay two lists when what is between them goes.
        assertEquals("${ol("a")}${ol("c", "d")}<p>z</p>", typist.at(2).backspace().html)
    }

    @Test
    fun `a list made at the end of the note gets a paragraph after it, and one undo takes both back`() {
        val typist = Typist("<p>a</p>").run { toggleList(BULLET, TextSelection(1)) }
        assertEquals("${ul("a")}<p></p>", typist.html)
        assertEquals("<p>a</p>", typist.undo().html)
    }

    @Test
    fun `typing a list, with a mark that runs across its items`() {
        val typist = Typist("<p></p>").run { toggleList(ORDERED, TextSelection(0)) }.type("one\ntwo")
        typist.run { toggleMark(BOLD, typist.selection) }.type("!\nx\n\ny")
        assertEquals("${ol("one", "two<strong>!</strong>", "<strong>x</strong>")}<p>y</p><p></p>", typist.html)
    }

    @Test
    fun `a delete across three blocks at once`() {
        val html = "<h1>t</h1>${ul("a", "b")}${ol("c", "d")}<p>z</p>"
        assertEquals("<h1>t</h1>${ul("a", "d")}<p>z</p>", Typist(html).select(4, 8).backspace().type("").html)
        assertEquals("<h1>td</h1><p>z</p>", Typist(html).select(1, 8).backspace().html)
        // One whole list between two others: they stay two lists.
        val three = Typist("${ul("a")}${ol("b", "c")}${ul("d")}<p></p>").select(2, 5).backspace()
        assertEquals("${ul("a")}${ul("d")}<p></p>", three.html)
    }

    /** Every key, command and paste in any order: the note stays one the web can store, and undo returns every step. */
    @Test
    fun `anything at all keeps lists whole, saves what opens again, and undoes`() {
        val notes = listOf(
            "${ul("a", "<strong>b</strong>c", "")}<h2>h</h2>${ol("d<br>e", "f")}${ol("g")}<p></p>",
            "<p>one</p>${ul("two")}${ul("three", "four")}",
            ul(""),
        )
        repeat(400) { seed ->
            val random = Random(seed)
            val html = notes[seed % notes.size]
            val typist = Typist(html)
            val seen = mutableListOf(html)
            repeat(40) { step ->
                val length = typist.buffer.text.length
                val a = random.nextInt(length + 1)
                val b = if (random.nextInt(3) > 0) a else random.nextInt(length + 1)
                typist.select(minOf(a, b), maxOf(a, b))
                val selection = typist.selection
                when (random.nextInt(12)) {
                    0, 1 -> typist.backspace()
                    2, 3 -> typist.deleteForward()
                    4 -> typist.type("\n")
                    5 -> typist.type("x")
                    6 -> typist.run { toggleList(if (random.nextBoolean()) BULLET else ORDERED, selection) }
                    7 -> typist.run { liftItems(selection) }
                    8 -> typist.run { toggleHeading(HeadingLevel.TWO, selection) }
                    9 -> typist.run { setBlock(EditorBlock.Paragraph, selection) }
                    10 -> typist.hardBreak()
                    else -> typist.paste(html = PASTES.random(random))
                }
                val saved = NoteHtmlSerializer.serializeForSave(typist.engine.document)
                assertTrue(openNote(saved) is NoteOpening.Editable, "seed $seed step $step: $saved")
                seen += typist.html
            }
            while (typist.engine.canUndo) assertTrue(typist.undo().html in seen, "seed $seed undo")
            assertEquals(html, typist.html, "seed $seed undone")
            while (typist.engine.canRedo) typist.redo()
            assertEquals(seen.last(), typist.html, "seed $seed redone")
        }
    }

    private companion object {
        val PASTES = listOf("<b>p</b>", "<p>p</p><h1>q</h1>", "<ul><li>p</li><li>q</li></ul><p>r</p><ul><li>s</li></ul>", "<ol><li>p</li></ol>", "<img>")
    }
}
