package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind.BULLET
import com.yidhan.core.notehtml.ListKind.ORDERED
import com.yidhan.core.notehtml.MAX_LIST_DEPTH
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

    // Nested lists

    private val nested = "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li><li><p>c</p></li></ul>"

    @Test
    fun `tab changes nothing outside a list, in a first item, and across lists`() {
        for ((html, from, to) in listOf(
            Triple("<p>x</p>${ul("a", "b")}<p></p>", 0, 0),
            Triple("<h2>x</h2><p>y</p>", 1, 1),
            Triple("${ul("a", "b")}<p></p>", 0, 0),
            Triple("$nested<p></p>", 2, 2),
            Triple("${ul("a", "b")}<p></p>", 0, 3),
            Triple("${ul("a", "b")}${ul("c", "d")}<p></p>", 2, 5),
            Triple("${ul("a", "b")}<p>c</p>", 2, 5),
            Triple("${ul("a")}<p></p>", 2, 2),
        )) {
            val typist = Typist(html).select(from, to)
            assertFalse(typist.engine.canSinkItems(typist.selection), html)
            assertFalse(typist.engine.sinkItems(typist.selection), html)
            assertFalse(typist.engine.canUndo, html)
            assertEquals(EditorSave.Unchanged, typist.session.takeSave())
        }
    }

    @Test
    fun `tab and shift+tab, and undo`() {
        val typist = Typist("${ul("a", "b", "c")}<p></p>").at(2)
        assertTrue(typist.engine.canSinkItems(typist.selection))
        typist.run { sinkItems(selection = typist.selection) }
        assertEquals("$nested<p></p>", typist.html)
        typist.run { liftItems(typist.selection) }
        assertEquals("${ul("a", "b", "c")}<p></p>", typist.html)
        assertEquals("$nested<p></p>", typist.undo().html)
        assertEquals(EditorSave.Unchanged, typist.undo().session.takeSave())
        assertFalse(typist.engine.canUndo)
    }

    @Test
    fun `no key, button or paste nests deeper than a note that opens`() {
        fun deep(depth: Int, item: String): String = if (depth == 0) "" else "<ul><li><p>a</p>${deep(depth - 1, item)}</li>${if (depth == 1) item else ""}</ul>"
        val html = "${deep(MAX_LIST_DEPTH, "<li><p>b</p></li>")}<p></p>"
        val typist = Typist(html)
        val last = TextSelection(typist.buffer.text.length - 1)
        assertFalse(typist.engine.sinkItems(last))
        typist.at(last.start).paste(html = "<p>x</p><ul><li>y<ul><li>z</li></ul></li></ul>")
        assertTrue(openNote(typist.html) is NoteOpening.Editable)
        assertEquals(html, typist.undo().html)
        val wrapped = Typist("<p>p</p>$html").run { toggleList(BULLET, TextSelection(0, 3)) }
        assertTrue(openNote(wrapped.html) is NoteOpening.Editable)
    }

    @Test
    fun `a list button joins the list it changed with its neighbours, and no other lists`() {
        val inNested = "${ul("x")}<ul><li><p>a</p>${ol("b")}</li></ul>${ul("y")}<p></p>"
        assertEquals("${ul("x")}<ul><li><p>a</p>${ul("b")}</li></ul>${ul("y")}<p></p>", Typist(inNested).run { toggleList(BULLET, TextSelection(4)) }.html)
        val around = "<ul><li><p>a</p>${ul("b")}${ul("c")}</li></ul>${ol("d")}${ul("e")}<p></p>"
        assertEquals("<ul><li><p>a</p>${ul("b")}${ul("c")}</li><li><p>d</p></li><li><p>e</p></li></ul><p></p>", Typist(around).run { toggleList(BULLET, TextSelection(6)) }.html)
    }

    @Test
    fun `a paragraph taken out from between a nested item and what followed it stays out`() {
        val html = "<ul><li><p>a</p>${ol("b", "", "d")}</li><li><p>c</p></li></ul><p></p>"
        val typist = Typist(html).at(4).run { setBlock(EditorBlock.Paragraph(), TextSelection(4)) }
        val split = "<ul><li><p>a</p>${ol("b")}</li></ul><p></p>${ol("d")}${ul("c")}<p></p>"
        assertEquals(split, typist.html)
        // The halves stay apart when it goes. Its text would have joined the nested item.
        assertEquals("<ul><li><p>a</p>${ol("b")}</li></ul>${ol("d")}${ul("c")}<p></p>", typist.at(4).backspace().html)
        typist.undo().undo()
        assertEquals(html, typist.html)
    }

    // Copy

    @Test
    fun `a copy is null for a caret, and holds only what is selected`() {
        val html = "<h1>secret</h1><ol><li><p>one</p><ul><li><p>t<strong>wo</strong></p></li><li><p>three</p></li></ul></li><li><p>four</p></li></ol><p>last</p>"
        val typist = Typist(html)
        fun copy(from: Int, to: Int) = typist.engine.copy(TextSelection(from, to))!!.let { it.text to it.html }
        assertEquals(null, typist.engine.copy(TextSelection(3)))
        assertEquals("cre" to "<h1 data-pm-slice=\"1 1 []\">cre</h1>", copy(2, 5))
        val item = "[&quot;bulletList&quot;,null,&quot;listItem&quot;,null]"
        assertEquals("wo" to "<p data-pm-slice=\"1 1 $item\"><strong>wo</strong></p>", copy(12, 14))
        // The items around the first one are not selected, so they and their text are not there.
        assertEquals(
            "wo\nthree\nfo" to "<ul data-pm-slice=\"3 3 []\"><li><p><strong>wo</strong></p></li><li><p>three</p></li></ul><ol><li><p>fo</p></li></ol>",
            copy(12, 23),
        )
        assertEquals("ne\nt" to "<ol data-pm-slice=\"3 5 []\"><li><p>ne</p><ul><li><p>t</p></li></ul></li></ol>", copy(8, 12))
        assertFalse(typist.engine.canUndo)
        assertEquals(html, typist.html)
    }

    @Test
    fun `an outer item after the first copied one goes on in its list`() {
        val typist = Typist("<ul><li><p>a</p>${ul("b", "c")}</li><li><p>d</p>${ul("e")}</li></ul><p></p>")
        val copied = typist.select(4, 9).copyTo(Typist("<p></p>"), 0)
        assertEquals("<ul><li><p>c</p></li><li><p>d</p>${ul("e")}</li></ul><p></p>", copied.html)
    }

    @Test
    fun `a copy pasted in an empty note is the selection, marks, spaces, breaks and stars too`() {
        val html = "<h2>a  b</h2>$nested<p>*x* <strong>b<em>c</em></strong><br>&lt;i&gt; &amp; \uD83D\uDC4D &nbsp;</p>${ol("d", "")}<p></p>"
        val typist = Typist(html)
        val all = typist.select(0, typist.buffer.text.length).copyTo(Typist("<p></p>"), 0)
        assertEquals(html, all.html)
        assertEquals("<p>\uD83D\uDC4D</p>", typist.after("& ").let { it.select(it.selection.start, it.selection.start + 1) }.copyTo(Typist("<p></p>"), 0).html, "half an emoji")
    }

    @Test
    fun `whatever is copied, a paste gives it back whole`() {
        fun copy(typist: Typist, from: Int, to: Int) = typist.engine.copy(TextSelection(from, to))!!
        // A break at the end, and a break alone.
        assertEquals("<p>a<br></p>", Typist("<p>a<br>b</p>").select(0, 2).copyTo(Typist("<p></p>"), 0).html)
        assertEquals("<p>x<br>y</p>", Typist("<p>a<br>b</p>").select(1, 2).copyTo(Typist("<p>xy</p>"), 1).html)

        val typist = Typist("<h2>a <br></h2>$nested<p><strong>b<br></strong></p><ol><li><p><br>&nbsp;c</p>${ul("", "d<br><br>", "e")}</li><li><p>f</p></li></ol><p><br></p>")
        val length = typist.buffer.text.length
        for (from in 0 until length) for (to in from + 1..length) {
            val copied = copy(typist, from, to)
            val pasted = Typist("<p></p>").paste(copied.html, copied.text)
            assertEquals(copied.text, pasted.buffer.text.substring(0, to - from), "$from to $to")
            assertEquals(copied.html, copy(pasted, 0, to - from).html, "$from to $to")
        }
    }

    /** Every key, command and paste in any order: the note stays one the web can store, and undo returns every step. */
    @Test
    fun `anything at all keeps lists whole, saves what opens again, and undoes`() {
        val notes = listOf(
            "${ul("a", "<strong>b</strong>c", "")}<h2>h</h2>${ol("d<br>e", "f")}${ol("g")}<p></p>",
            "<p>one</p>${ul("two")}${ul("three", "four")}",
            ul(""),
            "<ul><li><p>a</p>${ol("b", "")}${ul("c")}</li><li><p></p>$nested</li></ul><p>d</p><ol><li><p>e</p>$nested</li></ol>",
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
                when (random.nextInt(16)) {
                    0, 1 -> typist.backspace()
                    2, 3 -> typist.deleteForward()
                    4 -> typist.type("\n")
                    5 -> typist.type("x")
                    6 -> typist.run { toggleList(if (random.nextBoolean()) BULLET else ORDERED, selection) }
                    7 -> typist.run { liftItems(selection) }
                    8 -> typist.run { toggleHeading(HeadingLevel.TWO, selection) }
                    9 -> typist.run { setBlock(EditorBlock.Paragraph(), selection) }
                    10 -> typist.hardBreak()
                    11, 12, 13 -> typist.run { sinkItems(selection) }
                    14 -> if (!selection.isCaret) typist.copyTo(typist, random.nextInt(length + 1))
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
        val PASTES = listOf("<b>p</b>", "<p>p</p><h1>q</h1>", "<ul><li>p</li><li>q</li></ul><p>r</p><ul><li>s</li></ul>", "<ol><li>p</li></ol>", "<img>", "<p>p</p><ul><li>q<ol><li>r</li></ol></li></ul>",
            "<ul><li>p<ol><li>q</li></ol></li><li>r</li></ul><p>s</p>")
    }
}
