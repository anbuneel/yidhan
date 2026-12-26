package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.ITALIC
import com.yidhan.core.notehtml.HeadingLevel
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The expected HTML of the block cases is what Tiptap gives for the same keys. */
class EditorEngineTest {
    // Return and hard breaks

    @Test
    fun `return splits a paragraph and a heading, and starts a paragraph after a heading`() {
        fun enter(html: String, at: Int) = Typist(html).at(at).type("\n").html
        assertEquals("<p>ab</p><p>cd</p>", enter("<p>abcd</p>", 2))
        assertEquals("<h1>a</h1><h1>bc</h1><p>x</p>", enter("<h1>abc</h1><p>x</p>", 1))
        assertEquals("<p></p><h1>abc</h1><p>x</p>", enter("<h1>abc</h1><p>x</p>", 0))
        assertEquals("<h1>abc</h1><p></p><p>x</p>", enter("<h1>abc</h1><p>x</p>", 3))
        assertEquals("<h1></h1><p></p><p>x</p>", enter("<h1></h1><p>x</p>", 0))
        assertEquals("<h1>a</h1><h1>yz</h1><p></p>", Typist("<h1>abc</h1><p>xyz</p>").select(1, 5).type("\n").html)
    }

    @Test
    fun `return keeps bold on for the next letter, until the caret moves`() {
        val typist = Typist("<p><strong>bold</strong></p>").at(4).type("\n")
        assertEquals(setOf(BOLD), typist.engine.typingState(typist.selection).marks)
        assertEquals("<p><strong>bold</strong></p><p><strong>x</strong></p>", typist.type("x").html)
        val moved = Typist("<p><strong>bold</strong></p>").at(4).type("\n").at(0).at(5).type("x")
        assertEquals("<p><strong>bold</strong></p><p>x</p>", moved.html)
    }

    @Test
    fun `a hard break carries no mark and keeps the caret's marks`() {
        val typist = Typist("<p><strong>ab</strong>c</p>").at(1).hardBreak()
        assertEquals("<p><strong>a</strong><br><strong>b</strong>c</p>", typist.html)
        assertEquals("<p><strong>a</strong><br><strong>xb</strong>c</p>", typist.type("x").html)
        assertEquals("<h2>a<br>b</h2><p></p>", Typist("<h2>ab</h2>").at(1).hardBreak().html)
        assertEquals("<h2>a<br>d</h2><p></p>", Typist("<h2>ab</h2><p>cd</p>").select(1, 4).hardBreak().html)
    }

    @Test
    fun `backspace over a hard break joins the lines and leaves the block`() {
        assertEquals("<p>ab</p><h1>c</h1><p></p>", Typist("<p>a<br>b</p><h1>c</h1><p></p>").at(2).backspace().html)
    }

    @Test
    fun `typing after a hard break takes the break's marks`() {
        assertEquals("<p><strong>b<br>x</strong>c</p>", Typist("<p><strong>b<br></strong>c</p>").at(2).type("x").html)
        assertEquals("<p>b<br>x<strong>c</strong></p>", Typist("<p>b<br><strong>c</strong></p>").at(2).type("x").html)
    }

    // Deleting across paragraphs

    @Test
    fun `backspace at a paragraph start joins, and an empty paragraph before just goes`() {
        fun back(html: String, at: Int) = Typist(html).at(at).backspace().html
        assertEquals("<p>aabc</p><p>x</p>", back("<p>a</p><h1>abc</h1><p>x</p>", 2))
        assertEquals("<h1>abc</h1><p>x</p>", back("<p></p><h1>abc</h1><p>x</p>", 1))
        assertEquals("<p>x</p>", back("<h1></h1><p>x</p>", 1))
        assertEquals("<p>z</p><p></p><p>y</p>", back("<p>z</p><h1></h1><p></p><p>y</p>", 3))
        assertEquals("<p>z</p><h1></h1><p>y</p>", back("<p>z</p><p></p><h1></h1><p>y</p>", 3))
        assertEquals("<h1>a</h1><p></p>", back("<h1>a</h1><p></p>", 2))
    }

    @Test
    fun `a deleted selection leaves the block ProseMirror leaves`() {
        fun delete(html: String, from: Int, to: Int) = Typist(html).select(from, to).backspace().html
        assertEquals("<p>d</p><p>y</p>", delete("<h1>ab</h1><p>cd</p><p>y</p>", 0, 4))
        assertEquals("<h1></h1><p>y</p>", delete("<h1>ab</h1><p>cd</p><p>y</p>", 0, 5))
        assertEquals("<h1>ad</h1><p>y</p>", delete("<h1>ab</h1><p>cd</p><p>y</p>", 1, 4))
        assertEquals("<p></p>", delete("<h1>ab</h1><p>cd</p>", 0, 5))
    }

    @Test
    fun `typing over everything keeps the first block`() {
        assertEquals("<h1>x</h1><p></p>", Typist("<h1>ab</h1><p>c<br>d</p><h2>e</h2><p>f</p>").select(0, 10).type("x").html)
        assertEquals("<p>z</p>", Typist("").select(0, 0).type("z").html)
    }

    @Test
    fun `an emptied last heading stays a heading`() {
        val typist = Typist("<p>a</p><h1>b</h1>").at(3).backspace()
        assertEquals("<p>a</p><h1></h1><p></p>", typist.html)
        assertEquals("<p>a</p><h1>c</h1><p></p>", typist.type("c").html)
    }

    // Marks

    @Test
    fun `a letter takes the marks before it, and at a paragraph start the marks after it`() {
        assertEquals("<p><strong>xb</strong></p>", Typist("<p><strong>b</strong></p>").at(0).type("x").html)
        assertEquals("<p>a<em>bx</em>c</p>", Typist("<p>a<em>b</em>c</p>").at(2).type("x").html)
        assertEquals("<p>ax<em>b</em></p>", Typist("<p>a<em>b</em></p>").at(1).type("x").html)
    }

    /** The spike's known gap: the letters alone do not say which "l" is new. */
    @Test
    fun `a letter that repeats its neighbour across a boundary takes the caret's side`() {
        val html = "<p>hel<strong>lo</strong></p>"
        assertEquals("<p>hell<strong>lo</strong></p>", Typist(html).at(3).change(0, 5, "helllo").html)
        assertEquals("<p>he<strong>lo</strong></p>", Typist(html).at(3).change(0, 5, "helo").html)
        assertEquals("<p>hel<strong>llo</strong></p>", Typist(html).at(4).change(0, 5, "helllo").html)
    }

    @Test
    fun `text typed over a selection takes its first letter's marks, and so does text typed after deleting it`() {
        assertEquals("<p>a<strong>x</strong>d</p>", Typist("<p>a<strong>b</strong>cd</p>").select(1, 3).type("x").html)
        assertEquals("<p>a<strong>x</strong>d</p>", Typist("<p>a<strong>b</strong>cd</p>").select(1, 3).backspace().type("x").html)
    }

    @Test
    fun `a mark is on for a selection only when every letter has it`() {
        val typist = Typist("<p>a<strong>b</strong></p><p><strong>c</strong></p>")
        assertEquals(emptySet(), typist.engine.typingState(TextSelection(0, 2)).marks)
        assertEquals(setOf(BOLD), typist.engine.typingState(TextSelection(1, 4)).marks)
        assertEquals("<p><strong>ab</strong></p><p><strong>c</strong></p>", typist.run { toggleMark(BOLD, TextSelection(0, 4)) }.html)
        assertEquals("<p>ab</p><p>c</p>", typist.run { toggleMark(BOLD, TextSelection(0, 4)) }.html)
    }

    @Test
    fun `a mark never cuts an emoji in half`() {
        val typist = Typist("<p>a\uD83D\uDC4Db</p>").run { toggleMark(BOLD, TextSelection(2, 3)) }
        assertEquals("<p>a<strong>\uD83D\uDC4D</strong>b</p>", typist.html)
        assertEquals("<p>a<strong>\uD83D\uDC4E</strong>b</p>", typist.at(3).change(1, 3, "\uD83D\uDC4E").html)
    }

    @Test
    fun `the heading button switches between headings and back`() {
        val typist = Typist("<p>a <em>b</em></p><p></p>").at(1)
        assertEquals("<h1>a <em>b</em></h1><p></p>", typist.run { toggleHeading(HeadingLevel.ONE, TextSelection(1)) }.html)
        assertEquals("<h2>a <em>b</em></h2><p></p>", typist.run { toggleHeading(HeadingLevel.TWO, TextSelection(1)) }.html)
        assertEquals("<p>a <em>b</em></p><p></p>", typist.run { toggleHeading(HeadingLevel.TWO, TextSelection(1)) }.html)
        val mixed = Typist("<p>b</p><h1>a</h1><p></p>").run { toggleHeading(HeadingLevel.ONE, TextSelection(0, 3)) }
        assertEquals("<h1>b</h1><h1>a</h1><p></p>", mixed.html)
    }

    // Undo

    @Test
    fun `undo takes back one word at a time, with its marks and blocks`() {
        val html = "<h1>One</h1><p><strong>two</strong></p>"
        val typist = Typist(html).at(7).type(" three four")
        assertEquals("<h1>One</h1><p><strong>two three </strong></p>", typist.undo().html)
        assertEquals("<h1>One</h1><p><strong>two </strong></p>", typist.undo().html)
        assertEquals(html, typist.undo().html)
        assertEquals(TextSelection(7), typist.selection)
        assertEquals("<h1>One</h1><p><strong>two three four</strong></p>", typist.redo().redo().redo().html)
        assertEquals(TextSelection(18), typist.selection)
    }

    /** The added last paragraph is a second place the same step changed. */
    @Test
    fun `undo also takes back the paragraph added after a last heading`() {
        val html = "<p>a</p><p>b</p><h1>c</h1>"
        val typist = Typist(html).at(1).type("xyz")
        assertEquals("<p>axyz</p><p>b</p><h1>c</h1><p></p>", typist.html)
        assertEquals(html, typist.undo().html)
        assertEquals("<p>axyz</p><p>b</p><h1>c</h1><p></p>", typist.redo().html)
        assertEquals(html, typist.undo().html)
    }

    /** Gboard's correction, letter by letter as the engine sees it. */
    @Test
    fun `a corrected word keeps each unchanged letter's marks, and undo returns the old word`() {
        val html = "<p>a <em>t</em><strong>eh</strong></p><h1>b</h1>"
        val typist = Typist(html).at(5).change(2, 5, "")
        typist.engine.correctDeleted()
        typist.change(2, 2, "the ")
        assertEquals("<p>a <em>t</em><strong>he </strong></p><h1>b</h1><p></p>", typist.html)
        assertEquals(html, typist.undo().html)
        assertEquals("<p>a <em>t</em><strong>he </strong></p><h1>b</h1><p></p>", typist.redo().html)
        // Nothing was deleted just before, so this is plain typing.
        typist.engine.correctDeleted()
        assertEquals("<p>xa <em>t</em><strong>he </strong></p><h1>b</h1><p></p>", typist.at(0).type("x").html)
    }

    @Test
    fun `typing in another place starts another step`() {
        val typist = Typist("<p>one two</p>").at(3).type("x")
        typist.change(5, 8, "twos")
        assertEquals("<p>onex two</p>", typist.undo().html)
    }

    @Test
    fun `a new edit after undo drops redo, and a word sent again does not`() {
        val typist = Typist("<p>a</p>").at(1).type("b").undo()
        typist.change(0, 1, "a")
        assertTrue(typist.engine.canRedo)
        typist.type("c")
        assertTrue(!typist.engine.canRedo)
    }

    // Anything at all

    @Test
    fun `random edits undo to the first note and redo to the last`() {
        val pieces = listOf("a", "the", "\n", " ", "\uD83D\uDC4D", "x\ny", "", "a.com ", "b.org\nc")
        val headings = HeadingLevel.entries.map { EditorBlock.Heading(it) } + EditorBlock.Paragraph()
        for (seed in 1..400) {
            val random = Random(seed)
            val first = "<h1>on<em>e</em></h1><p><strong>two</strong> th<br>ree <code>c</code> " +
                "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://a.example\">li<u>nk</u></a></p><p></p><h2>four</h2>"
            val typist = Typist(first)
            repeat(40) {
                // Letter positions only: a keyboard does not cut an emoji in half.
                val places = (0..typist.buffer.text.length).filter { it == 0 || !typist.buffer.text[it - 1].isHighSurrogate() }
                val (a, b) = listOf(places.random(random), places.random(random)).sorted()
                when (random.nextInt(10)) {
                    0, 1 -> typist.at(a).type(pieces.filter { it.length < 2 }.random(random))
                    2 -> typist.select(a, b).change(a, b, pieces.random(random))
                    3 -> typist.at(b).change(a, b, pieces.random(random))
                    4 -> if (random.nextBoolean()) typist.at(a).hardBreak() else typist.at(b).change(a, b, "").also {
                        typist.engine.correctDeleted()
                        typist.change(a, a, pieces.random(random))
                    }
                    5 -> typist.select(a, b).run { toggleMark(EditableMark.entries.random(random), typist.selection) }
                    6 -> typist.select(a, b).run { setBlock(headings.random(random), typist.selection) }
                    7 -> typist.select(a, b).link(listOf(null, "https://a.example", "tel:1").random(random))
                    8 -> typist.at(places.last()).run { exitMark(typist.selection) }
                    else -> typist.at(a).run { toggleMark(EditableMark.entries.random(random), typist.selection) }
                }
                typist.buffer.checkBlocks()
                val save = typist.session.takeSave()
                if (save is EditorSave.Html) assertTrue(openNote(save.html) is NoteOpening.Editable, "seed $seed: ${save.html}")
            }
            val last = typist.html
            var steps = 0
            while (typist.engine.canUndo) { typist.undo(); steps++ }
            assertEquals(first, typist.html, "seed $seed undone")
            repeat(steps) { typist.redo() }
            assertEquals(last, typist.html, "seed $seed redone")
        }
    }
}
