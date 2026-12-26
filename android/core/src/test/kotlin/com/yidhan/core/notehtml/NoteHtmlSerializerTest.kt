package com.yidhan.core.notehtml

import com.yidhan.core.notehtml.EditableBlock.Heading
import com.yidhan.core.notehtml.EditableBlock.ItemList
import com.yidhan.core.notehtml.EditableBlock.Paragraph
import com.yidhan.core.notehtml.EditableInline.HardBreak
import com.yidhan.core.notehtml.EditableInline.Text
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.ITALIC
import kotlin.test.Test
import kotlin.test.assertEquals

// The serializer, then the rules for what Android saves. Every input is synthetic.
class NoteHtmlSerializerTest {
    private val b = setOf(BOLD)
    private val i = setOf(ITALIC)

    private fun written(vararg content: EditableInline) = NoteHtmlSerializer.serialize(EditableDocument(listOf(Paragraph(content.toList()))))
    private fun saved(vararg blocks: EditableBlock) = NoteHtmlSerializer.serializeForSave(EditableDocument(blocks.toList()))
    private fun savedText(vararg content: EditableInline) = saved(Paragraph(content.toList()))
    private fun list(kind: ListKind, vararg items: String) = ItemList(kind, items.map { EditableListItem(listOf(Text(it))) })

    @Test
    fun `bold is outside italic whatever order they were applied in`() {
        assertEquals("<p><strong><em>x</em></strong></p>", written(Text("x", linkedSetOf(ITALIC, BOLD))))
    }

    @Test
    fun `a mark stays open across neighbours that share it`() {
        assertEquals(
            "<p><strong>a<em>b</em></strong><em>c</em>d</p>",
            written(Text("a", b), Text("b", b + i), Text("c", i), Text("d")),
        )
        assertEquals("<p><strong>a<br>b</strong></p>", written(Text("a", b), HardBreak(b), Text("b", b)))
    }

    @Test
    fun `split runs join and empty text goes`() {
        assertEquals("<p><strong>ab</strong></p>", written(Text("a", b), Text("", i), Text("b", b), Text("")))
    }

    @Test
    fun `only ampersand, angles and the no-break space are escaped`() {
        assertEquals("<p>&amp; &lt; &gt; &nbsp; \" ' \u00A9 \u00E9</p>", written(Text("& < > \u00A0 \" ' \u00A9 \u00E9")))
    }

    @Test
    fun `every save ends in a paragraph, and gets no second one`() {
        assertEquals("<p></p>", saved())
        assertEquals("<h1>h</h1><p></p>", saved(Heading(HeadingLevel.ONE, listOf(Text("h")))))
        assertEquals("<ol><li><p>a</p></li></ol><p></p>", saved(list(ListKind.ORDERED, "a")))
        assertEquals("<ul><li><p>a</p></li></ul><p></p>", saved(list(ListKind.BULLET, "a"), Paragraph(emptyList())))
        assertEquals("<p>a</p>", savedText(Text("a")))
    }

    @Test
    fun `a list with no items is not written`() {
        assertEquals("<p>a</p>", saved(Paragraph(listOf(Text("a"))), list(ListKind.BULLET)))
    }

    @Test
    fun `spaces are written so the web keeps them`() {
        for ((text, html) in listOf(
            "a b" to "a b",
            "a  b" to "a &nbsp;b",
            "a   b" to "a &nbsp; b",
            " a" to "&nbsp;a",
            "a " to "a&nbsp;",
            "a  " to "a &nbsp;",
            " " to "&nbsp;",
            "  " to "&nbsp;&nbsp;",
            "a\tb" to "a b",
            "a\nb" to "a b",
            "a\r\nb" to "a &nbsp;b",
            "a\u2028b" to "a b",
            "a\u0000b" to "a b",
            "a\u00A0 b" to "a&nbsp; b",
        )) assertEquals("<p>$html</p>", savedText(Text(text)), text)
    }

    @Test
    fun `space rules cross marks and stop at breaks`() {
        assertEquals("<p><strong>a </strong>&nbsp;b</p>", savedText(Text("a ", b), Text(" b")))
        assertEquals("<p>a<em>&nbsp;</em></p>", savedText(Text("a"), Text(" ", i)))
        // ProseMirror keeps a space before a break and drops one after it.
        assertEquals("<p>a <br>&nbsp;b</p>", savedText(Text("a "), HardBreak(), Text(" b")))
        assertEquals("<p>a <br></p>", savedText(Text("a "), HardBreak()))
    }

    @Test
    fun `space rules apply in headings and items`() {
        assertEquals("<h3>&nbsp;h&nbsp;</h3><p></p>", saved(Heading(HeadingLevel.THREE, listOf(Text(" h ")))))
        assertEquals("<ul><li><p>a &nbsp;b</p></li></ul><p></p>", saved(list(ListKind.BULLET, "a  b")))
    }
}
