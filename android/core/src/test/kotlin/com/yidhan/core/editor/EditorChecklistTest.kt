package com.yidhan.core.editor

import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.ListKind.BULLET
import com.yidhan.core.notehtml.ListKind.ORDERED
import com.yidhan.core.notehtml.ListKind.TASK
import com.yidhan.core.notehtml.NoteHtmlSerializer
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * Checklists. `EditorListCorpusTest` replays what the web stores for each key, command and tick;
 * these test where the rules must not fire, undo, copies, and what Android decides for itself.
 */
class EditorChecklistTest {
    private fun ul(vararg items: String) = items.joinToString("", "<ul>", "</ul>") { "<li><p>$it</p></li>" }
    private fun li(text: String, lists: String) = "<li><p>$text</p>$lists</li>"
    private fun task(text: String, checked: Boolean = false, lists: String = "") = "${NoteHtmlSerializer.taskItemOpen(checked)}<p>$text</p>$lists</div></li>"
    private fun done(text: String, lists: String = "") = task(text, true, lists)
    private fun tl(vararg items: String) = "<ul data-type=\"taskList\">${items.joinToString("")}</ul>"

    private fun Typist.tick(at: Int) = run { assertTrue(toggleTask(at, selection)) }
    private fun Typist.lift() = run { assertTrue(liftItems(selection)) }
    private fun Typist.toggle(kind: ListKind) = run { toggleList(kind, selection) }

    // Where nothing should happen

    @Test
    fun `a tick outside a checklist changes nothing`() {
        for (html in listOf("<p>a</p><p></p>", "<h2>a</h2><p></p>", "${ul("a")}<p></p>", "<ol>${li("a", tl(task("b")))}</ol><p></p>")) {
            val typist = Typist(html)
            assertFalse(typist.engine.toggleTask(0, TextSelection(0)), html)
            assertFalse(typist.engine.toggleTask(typist.buffer.text.length, TextSelection(0)), html)
            assertFalse(typist.engine.canUndo, html)
            assertEquals(EditorSave.Unchanged, typist.session.takeSave())
        }
    }

    @Test
    fun `backspace joins the item before only for a bullet or number right after a checklist`() {
        fun first(html: String, at: Int) = Typist(html).at(at).backspace().html
        assertEquals("${ul("a")}<p>b</p><p></p>", first("${ul("a")}${tl(done("b"))}<p></p>", 2), "a task after bullets")
        assertEquals("${tl(task("a"))}<p>b</p><p></p>", first("${tl(task("a"), task("b"))}<p></p>", 2), "a task")
        assertEquals("${tl(task("a"))}<p>x</p><p>b</p><p></p>", first("${tl(task("a"))}<p>x</p>${ul("b")}<p></p>", 4), "a paragraph between")
        assertEquals("${tl(task("a"))}${ul("b")}<p>c</p><p></p>", first("${tl(task("a"))}${ul("b", "c")}<p></p>", 4), "the second bullet")
        // What is nested in a bullet item is in no checklist.
        assertEquals("<ul>${li("a", tl(task("b")))}</ul><p>c</p><p></p>", first("<ul>${li("a", tl(task("b")))}</ul>${ul("c")}<p></p>", 4))
        assertEquals("<p>a</p>${tl(task("b"))}<p></p>", first("${ul("a")}${tl(task("b"))}<p></p>", 0), "the start of the note")
    }

    @Test
    fun `a list button that would lift a list of the other kind changes nothing`() {
        val html = "${tl(done("a", ul("b", "c")), done("d"))}<p></p>"
        val typist = Typist(html).select(2, 7)
        assertFalse(typist.engine.toggleList(BULLET, typist.selection))
        assertFalse(typist.engine.canUndo)
        assertEquals(EditorSave.Unchanged, typist.session.takeSave())
        // The other two buttons change the bullet list, and the checklist around it keeps its ticks.
        assertEquals("${tl(done("a", tl(task("b"), task("c"))), done("d"))}<p></p>", typist.toggle(TASK).html)
    }

    @Test
    fun `a delete from one list into another of the other kind does not join them`() {
        assertEquals("${ul("a")}${tl(done("d"))}<p></p>", Typist("${ul("ab")}${tl(task("c"), done("d"))}<p></p>").select(1, 4).backspace().html)
        // Nested: the outer lists are both bullets and join, the inner ones do not.
        val nested = "<ul>${li("a", tl(done("b")))}</ul><ul>${li("c", ul("d", "e"))}</ul><p></p>"
        val joined = Typist(nested).select(3, 7).backspace()
        assertEquals("<ul>${li("a", tl(done("b")) + ul("e"))}</ul><p></p>", joined.html)
        assertEquals(nested, joined.undo().html)
    }

    // Ticks

    @Test
    fun `a tick changes no letter, moves no caret, and is one step to undo and redo`() {
        val html = "<p>x</p>${tl(task("a"), done("b"))}<p></p>"
        val ticked = "<p>x</p>${tl(task("a"), task("b"))}<p></p>"
        val typist = Typist(html).select(0, 3)
        typist.tick(4)
        assertEquals("x\na\nb\n", typist.buffer.text.toString())
        assertEquals(EditorSave.Html(ticked), typist.session.takeSave())
        typist.at(1).undo()
        assertEquals(TextSelection(0, 3), typist.selection)
        assertEquals(html, typist.html)
        assertEquals(ticked, typist.redo().html)
        assertFalse(typist.engine.canRedo)
    }

    @Test
    fun `ticking twice is no change to save`() {
        val typist = Typist("${tl(task("a"))}<p></p>")
        typist.tick(0).tick(1)
        assertEquals(EditorSave.Unchanged, typist.session.takeSave())
    }

    @Test
    fun `a tick ends a run of typing, so undo takes back one of the two`() {
        val typist = Typist("${tl(task(""))}<p></p>").type("ab").tick(0).type("c")
        assertEquals("${tl(done("abc"))}<p></p>", typist.html)
        assertEquals("${tl(done("ab"))}<p></p>", typist.undo().html)
        assertEquals("${tl(task("ab"))}<p></p>", typist.undo().html)
        assertEquals("${tl(task(""))}<p></p>", typist.undo().html)
    }

    @Test
    fun `return gives the new item an empty box, on whichever side it is`() {
        val html = "${tl(done("ab"))}<p></p>"
        assertEquals("${tl(done("ab"), task("x"))}<p></p>", Typist(html).at(2).type("\nx").html)
        assertEquals("${tl(done("a"), task("b"))}<p></p>", Typist(html).at(1).type("\n").html)
        assertEquals("${tl(task(""), done("ab"))}<p></p>", Typist(html).type("\n").html)
        assertEquals("${tl(task(""), done("", tl(task("b"))))}<p></p>", Typist("${tl(done("", tl(task("b"))))}<p></p>").type("\n").html)
        // A keyboard can send lines in one go.
        assertEquals("${tl(done("abx"), task("y"), task("z"))}<p></p>", Typist(html).at(2).change(2, 2, "x\ny\nz").html)
    }

    @Test
    fun `a tick does not come back when a list becomes a checklist again`() {
        val typist = Typist("${tl(done("a"))}<p></p>").toggle(BULLET)
        assertEquals("${ul("a")}<p></p>", typist.html)
        assertEquals("${tl(task("a"))}<p></p>", typist.toggle(TASK).html)
        assertEquals("<p>a</p><p></p>", typist.toggle(TASK).html)
        assertEquals("${tl(done("a"))}<p></p>", typist.undo().undo().undo().html)
    }

    @Test
    fun `out of one kind of list into the other, an item becomes a paragraph of the item around it`() {
        val typist = Typist("<ul>${li("a", tl(done("b"), done("c")))}</ul><p></p>").at(2).lift()
        assertEquals("<ul>${li("a", "<p>b</p>${tl(done("c"))}")}</ul><p></p>", typist.html)
        assertEquals("${tl(done("a", "<p>b</p>"))}<p></p>", Typist("${tl(done("a", ul("b")))}<p></p>").at(2).backspace().html)
        assertEquals("${tl(task("a", lists = "${ul("b")}<p></p>"))}<p></p>", Typist("${tl(task("a", lists = ul("b", "")))}<p></p>").at(4).type("\n").html)
    }

    @Test
    fun `a paragraph or heading from a ticked item, and a hard break in it`() {
        assertEquals("<h2>a</h2>${tl(done("b"))}<p></p>", Typist("${tl(done("a"), done("b"))}<p></p>").run { toggleHeading(HeadingLevel.TWO, TextSelection(0)) }.html)
        assertEquals("${tl(done("a<br>"))}<p></p>", Typist("${tl(done("a"))}<p></p>").at(1).hardBreak().html)
    }

    // Copy and paste

    @Test
    fun `a copy of a checklist brings its ticks, and one of a few words does not make a list elsewhere`() {
        val typist = Typist("${tl(done("one", tl(task("two"))), done("three"))}<p></p>")
        val all = typist.select(0, 13).copyTo(Typist("<p></p>"), 0)
        assertEquals("${tl(done("one", tl(task("two"))), done("three"))}<p></p>", all.html)
        val words = typist.select(1, 3).engine.copy(typist.selection)!!
        assertEquals("<p data-pm-slice=\"1 1 [&quot;taskList&quot;,null,&quot;taskItem&quot;,{&quot;checked&quot;:true}]\">ne</p>", words.html)
        assertEquals("${tl(done("ne"))}<p></p>", Typist("<p></p>").paste(words.html, words.text).html)
        assertEquals("<p>xney</p>", Typist("<p>xy</p>").at(1).paste(words.html, words.text).html)
    }

    @Test
    fun `a copy from a later paragraph of an item keeps that item's tick`() {
        fun copied(html: String, from: Int, to: Int) = Typist(html).select(from, to).copyTo(Typist("<p></p>"), 0).html
        val note = "${tl(done("one", "<p>two</p>"), task("three", lists = "<p>four</p>"))}<p></p>"
        assertEquals("${tl(done("two"))}<p></p>", copied(note, 4, 7))
        assertEquals("${tl(done("two"), task("three"))}<p></p>", copied(note, 4, 13))
        // The item before it has a tick, and its own has none.
        assertEquals("${tl(task("four"))}<p></p>", copied(note, 14, 18))
        // A bullet in an item with a tick has none.
        assertEquals("${ul("c")}<p></p>", copied("${tl(done("a", "<ul><li><p>b</p><p>c</p></li></ul>"))}<p></p>", 4, 5))
    }

    @Test
    fun `a copy from the web's editor keeps its ticks`() {
        fun paste(context: String) = Typist("<p></p>").paste("<p data-pm-slice='1 1 $context'>a</p>", "a").html
        assertEquals("${tl(done("a"))}<p></p>", paste("[\"taskList\",null,\"taskItem\",{\"checked\":true}]"))
        assertEquals("${tl(task("a"))}<p></p>", paste("[\"taskList\",null,\"taskItem\",{\"checked\":false}]"))
        // The ticked item is around the bullet the words are from.
        assertEquals("${ul("a")}<p></p>", paste("[\"taskList\",null,\"taskItem\",{\"checked\":true},\"bulletList\",null,\"listItem\",null]"))
        assertEquals("${tl(task("a"))}<p></p>", paste("[\"taskList\",null,\"taskItem\",{\"checked\":true},\"taskList\",null,\"taskItem\",{\"checked\":false}]"))
    }

    @Test
    fun `pasted HTML and Markdown checklists`() {
        val web = "<ul data-type=\"taskList\"><li data-type=\"taskItem\" data-checked=\"\"><label><input type=\"checkbox\"><span></span></label><div><p>a</p></div></li>" +
            "<li data-type=\"taskItem\"><p>b</p><ul><li data-checked=\"true\">c</li></ul></li></ul>"
        assertEquals("${tl(done("a"), task("b", lists = ul("c")))}<p></p>", Typist("<p></p>").paste(html = web).html)
        // It takes the place of an empty bullet, and goes into one with words.
        assertEquals("${tl(done("x"), done("b"))}<p></p>", Typist("${ul("")}<p></p>").paste(html = tl(done("x"), done("b"))).html)
        assertEquals("<ul>${li("ax", tl(done("b")))}</ul><p></p>", Typist("${ul("a")}<p></p>").at(1).paste(html = tl(done("x"), done("b"))).html)
        assertEquals("${tl(done("a"), task("b"))}${ul("c")}<p>- [y] d</p>".replace("</ul><p>- [y] d</p>", "<li><p>[y] d</p></li></ul><p></p>"),
            Typist("<p></p>").paste(text = "- [X] a\n- [ ] b\n- c\n- [y] d").html)
        // Not at the start of a line, and with no words after it.
        assertEquals("<p>x - [x] a <strong>b</strong></p>", Typist("<p></p>").paste(text = "x - [x] a **b**").html)
        assertEquals("<p>- [x]</p>", Typist("<p></p>").paste(text = "- [x]").html)
    }

    @Test
    fun `the words to copy after a failed save show the boxes`() {
        val typist = Typist("${tl(done("a", ul("b") + tl(task("c"))), task("d"))}<p></p>")
        assertEquals("T\n\n[x] a\n  • b\n  [ ] c\n[ ] d", typist.session.copyText("T"))
    }

    /** Every key, command, tick and paste in any order: the note stays one the web can store, and undo returns every step. */
    @Test
    fun `anything at all keeps lists whole, saves what opens again, and undoes`() {
        val notes = listOf(
            "${tl(done("a"), task("bc"), task(""))}${ul("d")}${tl(done("e"))}<p></p>",
            "<p>one</p>${tl(done("two", ul("three", "") + tl(done("four"))), task("five"))}<ol>${li("six", tl(done("seven"), task("")))}</ol>",
            "${ul("a")}${tl(done("b", ul("c")))}<h2>h</h2>",
        )
        val pastes = listOf("<p>p</p><p>q</p>", tl(done("p", ul("q")), task("r")), "${ul("p")}${tl(done("q"))}")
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
                val before = typist.html
                when (random.nextInt(15)) {
                    0, 1 -> typist.backspace()
                    2 -> typist.deleteForward()
                    3, 4 -> typist.type("\n")
                    5 -> typist.type("x")
                    6 -> typist.run { if (!toggleList(listOf(BULLET, ORDERED, TASK).random(random), selection)) assertEquals(before, typist.html) }
                    7 -> typist.run { liftItems(selection) }
                    8 -> typist.run { setBlock(EditorBlock.Paragraph(), selection) }
                    9, 10 -> typist.run { sinkItems(selection) }
                    11, 12 -> typist.run { toggleTask(random.nextInt(length + 1), selection) }
                    13 -> if (!selection.isCaret) typist.copyTo(typist, random.nextInt(length + 1))
                    else -> typist.paste(html = pastes.random(random))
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
}
