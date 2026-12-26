package com.yidhan.core.editor

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.ITALIC
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.NoteHtmlSerializer
import com.yidhan.core.notehtml.ReadOnlyReason
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** Where the editor must do nothing. */
class EditorShouldNotFireTest {
    private val unchanged = EditorSave.Unchanged

    /** Every stored note the editor opens, from the web's corpus and from Android's own saves. */
    private val openable = listOf("web-note-html.json" to "stored", "kotlin-note-html.json" to "html")
        .flatMap { (file, key) -> Fixtures.read(File("../../tests/contract-fixtures/$file")).list("cases").map { it.text(key) } }
        .distinct()
        .filter { openNote(it) is NoteOpening.Editable }

    @Test
    fun `an unedited note never reaches the save serializer`() {
        assertTrue(openable.size > 100, "only ${openable.size} notes")
        for (html in openable) {
            val typist = Typist(html) { error("serializeForSave ran for an unedited note: $html") }
            for (at in 0..typist.buffer.text.length) typist.at(at).engine.typingState(TextSelection(at))
            typist.at(0).run { toggleMark(BOLD, TextSelection(0)) }
            assertEquals(unchanged, typist.session.takeSave(), html)
            assertEquals(html, typist.html)
            typist.undo().redo()
            assertEquals(unchanged, typist.session.takeSave(), html)
        }
    }

    /** Saving this note as it stands would add a paragraph to it. */
    @Test
    fun `a note whose save form differs is still not saved unedited`() {
        val html = "<h1>Title</h1>"
        assertTrue(NoteHtmlSerializer.serializeForSave(Typist.note(html).document) != html)
        val typist = Typist(html)
        assertEquals(unchanged, typist.session.takeSave())
        typist.at(5).type("x").undo()
        assertEquals(unchanged, typist.session.takeSave())
        typist.redo()
        assertEquals(EditorSave.Html("<h1>Titlex</h1><p></p>"), typist.session.takeSave())
        assertEquals(unchanged, typist.session.takeSave())
    }

    @Test
    fun `typing and deleting it again is no change, in a note stored as nothing too`() {
        for (html in listOf("", "<p></p>", "<p>a <strong>b</strong></p>")) {
            val typist = Typist(html)
            typist.at(typist.buffer.text.length).type("xy").backspace().backspace()
            assertEquals(unchanged, typist.session.takeSave(), html)
        }
    }

    @Test
    fun `a word still composing is never handed to a save`() {
        val typist = Typist("<p>one </p>".replace(" ", "&nbsp;")) { error("serialized a half-finished word") }
        typist.at(4).type("tw")
        typist.buffer.isComposing = true
        assertEquals(EditorSave.Composing, typist.session.takeSave())
    }

    @Test
    fun `a keyboard that takes over a word and sends it back changes nothing`() {
        val html = "<p>he<strong>llo</strong> world</p>"
        val typist = Typist(html).at(5)
        typist.change(0, 5, "hello")
        assertEquals(html, typist.html)
        assertFalse(typist.engine.canUndo)
    }

    @Test
    fun `a note the gate refuses does not open`() {
        assertEquals(NoteOpening.ReadOnly(ReadOnlyReason.LIST_ITEM_CONTENT), openNote("<ul><li><p>a</p><ul><li><p>b</p></li></ul><p>c</p></li></ul><p></p>"))
        assertEquals(NoteOpening.ReadOnly(ReadOnlyReason.LINK), openNote("<p><a href=\"https://a.example\">a</a></p>"))
        assertEquals(NoteOpening.ReadOnly(ReadOnlyReason.NOT_STORED_FORM), openNote("<p>a<br /></p>"))
    }

    @Test
    fun `a mark does not leak out of its paragraph, or past a caret that moved`() {
        val typist = Typist("<p>plain <strong>bold</strong></p><p>next</p><p></p>")
        typist.before("next").type("x")
        typist.at(typist.buffer.text.length).type("y")
        assertEquals("<p>plain <strong>bold</strong></p><p>xnext</p><p>y</p>", typist.html)
        typist.at(2).run { toggleMark(ITALIC, TextSelection(2)) }
        typist.at(3).at(2).type("z")
        assertEquals("<p>plzain <strong>bold</strong></p><p>xnext</p><p>y</p>", typist.html)
    }

    @Test
    fun `a mark across paragraphs leaves the boundary between them plain`() {
        val typist = Typist("<p>one</p><p>two</p>").run { toggleMark(BOLD, TextSelection(0, 7)) }
        assertEquals("<p><strong>one</strong></p><p><strong>two</strong></p>", typist.html)
        assertEquals(0, typist.buffer.marks(3, 4)[0])
        assertFalse(typist.engine.toggleMark(BOLD, TextSelection(3, 4)), "only a boundary is selected")
    }

    @Test
    fun `a heading changes only the paragraphs the selection touches`() {
        val typist = Typist("<p>aa</p><p>bb</p><p>cc</p><p>dd</p>").run { setBlock(EditorBlock.Heading(HeadingLevel.THREE), TextSelection(4, 7)) }
        assertEquals("<p>aa</p><h3>bb</h3><h3>cc</h3><p>dd</p>", typist.html)
        // A selection that ends just after a paragraph does not touch the next one.
        val whole = Typist("<p>aa</p><p>bb</p>").run { setBlock(EditorBlock.Heading(HeadingLevel.TWO), TextSelection(0, 3)) }
        assertEquals("<h2>aa</h2><p>bb</p>", whole.html)
        assertFalse(whole.engine.setBlock(EditorBlock.Heading(HeadingLevel.TWO), TextSelection(1)))
    }

    @Test
    fun `replacing the note from outside clears undo and is not saved back`() {
        val typist = Typist("<p>old</p>").at(3).type("er")
        typist.session.replaceNote(Typist.note("<h1>new</h1>"))
        assertEquals(unchanged, typist.session.takeSave())
        assertFalse(typist.engine.canUndo)
        assertEquals("<h1>new</h1>", typist.undo().html)
    }
}
