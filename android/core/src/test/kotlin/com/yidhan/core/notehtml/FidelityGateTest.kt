package com.yidhan.core.notehtml

import com.yidhan.core.notehtml.EditableInline.HardBreak
import com.yidhan.core.notehtml.EditableInline.Text
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.ITALIC
import com.yidhan.core.notehtml.ReadOnlyReason.*
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals

// Where the gate must NOT open a note for editing comes first. Every input is synthetic.
class FidelityGateTest {
    private fun assertReadOnly(vararg cases: Pair<String, ReadOnlyReason>) {
        for ((html, reason) in cases) assertEquals(FidelityResult.ReadOnly(reason), FidelityGate.check(html), html)
    }

    private fun open(html: String): EditableDocument {
        val document = (FidelityGate.check(html) as? FidelityResult.Editable ?: error("read-only: $html")).document
        assertEquals(html, NoteHtmlSerializer.serialize(document))
        return document
    }

    @Test
    fun `what the web edits and Android does not yet is read-only`() {
        val link = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com\">x</a>"
        assertReadOnly(
            "<p><u>x</u></p>" to MARK,
            "<p><s>x</s></p>" to MARK,
            "<p><code>x</code></p>" to MARK,
            "<p><mark>x</mark></p>" to MARK,
            "<h1><strong>a<em>b<u>c</u></em></strong></h1><p></p>" to MARK,
            "<ul><li><p><s>x</s></p></li></ul><p></p>" to MARK,
            "<p>$link</p>" to LINK,
            "<p><strong>$link</strong></p>" to LINK,
            "<blockquote><p>q</p></blockquote><p></p>" to BLOCKQUOTE,
            "<pre><code>x</code></pre><p></p>" to CODE_BLOCK,
            "<p>a</p><hr><p>b</p>" to HORIZONTAL_RULE,
            "<p style=\"text-align: center;\">a</p>" to TEXT_ALIGN,
            "<h2 style=\"TEXT-ALIGN:right\">a</h2><p></p>" to TEXT_ALIGN,
            "<ul><li><p style=\"text-align: right;\">a</p></li></ul><p></p>" to TEXT_ALIGN,
            "<ul><li><p>a</p><p>b</p></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><p>a</p><h2>b</h2></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><p>a</p><ul><li><p>b</p></li></ul><p>c</p></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "${checklist(task("a", true, "<p>b</p>"))}<p></p>" to LIST_ITEM_CONTENT,
            "${checklist(task("<u>a</u>"))}<p></p>" to MARK,
        )
    }

    @Test
    fun `one such element anywhere refuses the whole note`() {
        val plain = "<h1>T</h1><p>a <strong>b</strong></p><ul><li><p>c</p></li></ul>"
        open("$plain<p>d</p>")
        assertReadOnly("$plain<p>d <u>e</u></p>" to MARK, "<hr>$plain<p>d</p>" to HORIZONTAL_RULE)
    }

    @Test
    fun `unknown tags, attributes and script links are read-only`() = assertReadOnly(
        "<p><a href=\"javascript:alert(1)\">x</a></p>" to LINK,
        "<p><a>x</a></p>" to LINK,
        "<p><span>x</span></p>" to OTHER_ELEMENT,
        "<p><kbd>x</kbd></p>" to OTHER_ELEMENT,
        "<div><p>x</p></div>" to OTHER_ELEMENT,
        "<h4>four</h4>" to HEADING_LEVEL,
        "<p style=\"color: red;\">x</p>" to ATTRIBUTE,
        "<p data-type=\"x\">x</p>" to ATTRIBUTE,
        "<p><strong style=\"color: red;\">x</strong></p>" to ATTRIBUTE,
        "<p>a<br data-type=\"x\">b</p>" to ATTRIBUTE,
        "<ul data-type=\"x\"><li><p>a</p></li></ul><p></p>" to ATTRIBUTE,
        "<ul><li data-type=\"x\"><p>a</p></li></ul><p></p>" to ATTRIBUTE,
        // Attributes and elements the parser drops: the compare finds them.
        "<p class=\"x\">x</p>" to NOT_STORED_FORM,
        "<p>x<script>alert(1)</script></p>" to NOT_STORED_FORM,
        "<p>x<img src=\"https://example.com/a.png\"></p>" to NOT_STORED_FORM,
        "<ol start=\"3\"><li><p>three</p></li></ol><p></p>" to NOT_STORED_FORM,
    )

    @Test
    fun `HTML the web would rewrite is refused, never repaired`() = assertReadOnly(
        "<p>a<br />b</p>" to NOT_STORED_FORM,
        "<p>&quot;x&quot;</p>" to NOT_STORED_FORM,
        "<p>a & b</p>" to NOT_STORED_FORM,
        "<p>a\u00A0b</p>" to NOT_STORED_FORM,
        "<p><em><strong>x</strong></em></p>" to NOT_STORED_FORM,
        "<p><strong>a</strong><strong>b</strong></p>" to NOT_STORED_FORM,
        "<p><strong></strong></p>" to NOT_STORED_FORM,
        "<p><b>x</b></p>" to NOT_STORED_FORM,
        "<p><i>x</i></p>" to NOT_STORED_FORM,
        "<P>a</P>" to NOT_STORED_FORM,
        "<p>a" to NOT_STORED_FORM,
        "<p>a</p>\n<p>b</p>" to NOT_STORED_FORM,
        "<p>a<!-- c -->b</p>" to NOT_STORED_FORM,
        "<p>a\u0000b</p>" to NOT_STORED_FORM,
        "loose text" to LOOSE_CONTENT,
        "<p>a</p>tail" to LOOSE_CONTENT,
        "<p>a\nb</p>" to WHITESPACE,
        "<p>a\tb</p>" to WHITESPACE,
        "<p>a\u2028b</p>" to WHITESPACE,
        "<ul></ul>" to EMPTY_LIST,
        "<ul><li><p>a</p><ol></ol></li></ul><p></p>" to EMPTY_LIST,
        "<ul><li><p>a</p>\n<ul><li><p>b</p></li></ul></li></ul><p></p>" to NOT_STORED_FORM,
        "<ul><li></li></ul><p></p>" to LIST_ITEM_CONTENT,
        "<ul><li>bare</li></ul><p></p>" to LIST_ITEM_CONTENT,
        "<ul><li><ul><li><p>a</p></li></ul></li></ul><p></p>" to LIST_ITEM_CONTENT,
    )

    private fun task(text: String, checked: Boolean = false, rest: String = "") = "${NoteHtmlSerializer.taskItemOpen(checked)}<p>$text</p>$rest</div></li>"
    private fun checklist(vararg items: String) = "<ul data-type=\"taskList\">${items.joinToString("")}</ul>"

    @Test
    fun `checklists open, in and around other lists`() {
        val html = checklist(task("a"), task("b", true, checklist(task("c", true)) + "<ol><li><p>d</p></li></ol>"), task("")) +
            "<ul><li><p>e</p>${checklist(task("f"))}</li></ul>"
        val items = (open(html).blocks[0] as EditableBlock.ItemList).also { assertEquals(ListKind.TASK, it.kind) }.items
        assertEquals(listOf(false, true, false), items.map { it.checked })
        assertEquals(listOf(ListKind.TASK, ListKind.ORDERED), items[1].lists.map { it.kind })
    }

    @Test
    fun `a checklist in any form but the web's is refused`() {
        val html = checklist(task("a", true), task("b"))
        fun edited(from: String, to: String) = html.replaceFirst(from, to).also { assertNotEquals(html, it) }
        assertReadOnly(
            checklist() to EMPTY_LIST,
            // The box does not match the tick, or is not there.
            edited(" checked=\"\"", "") to NOT_STORED_FORM,
            edited("data-checked=\"true\"", "data-checked=\"\"") to NOT_STORED_FORM,
            edited("data-checked=\"true\"", "data-checked=\"yes\"") to NOT_STORED_FORM,
            edited("<span></span>", "") to NOT_STORED_FORM,
            edited("<span></span>", "<span>words</span>") to NOT_STORED_FORM,
            edited(" disabled=\"\"", "") to NOT_STORED_FORM,
            edited(" data-type=\"taskItem\"", "") to NOT_STORED_FORM,
            edited("<div>", "<div><!-- x -->") to NOT_STORED_FORM,
            edited("<li ", "<li style=\"color: red\" ") to ATTRIBUTE,
            edited("<ul ", "<ul style=\"color: red\" ") to ATTRIBUTE,
            edited("</li>", "</li><li><p>x</p></li>") to NOT_STORED_FORM,
            edited("<p>a</p>", "a") to LIST_ITEM_CONTENT,
            // A checklist's item in a bullet list.
            "<ul>${task("a")}</ul>" to ATTRIBUTE,
        )
    }

    /** jsoup stops nesting at 512 levels, so the model cannot match: the note must stay closed, and not crash. */
    @Test
    fun `absurdly deep markup is refused`() = assertReadOnly(
        "<p>${"<strong><em>".repeat(5000)}x${"</em></strong>".repeat(5000)}</p>" to NOT_STORED_FORM,
        "${"<ul><li><p>a</p>".repeat(5000)}${"</li></ul>".repeat(5000)}" to LIST_DEPTH,
    )

    @Test
    fun `nested lists open, up to the depth the editor goes to`() {
        fun nested(depth: Int) = "${"<ul><li><p>a</p>".repeat(depth)}${"</li></ul>".repeat(depth)}"
        open(nested(MAX_LIST_DEPTH))
        assertReadOnly(nested(MAX_LIST_DEPTH + 1) to LIST_DEPTH)
        open("<ol><li><p>a</p><ul><li><p>b</p></li></ul><ul><li><p></p></li></ul></li><li><p>c</p></li></ol><p></p>")
    }

    @Test
    fun `opening adds no paragraph and drops no empty block`() {
        for (html in listOf(
            "<h1>alone</h1>", "<h2></h2>", "<p>a</p><h3>end</h3>", "<ol><li><p>end</p></li></ol>",
            "<ul><li><p>a</p></li><li><p></p></li></ul>", "<p></p><p></p>",
        )) open(html)
        assertEquals(EditableDocument(emptyList()), open(""))
        assertEquals(EditableDocument(listOf(EditableBlock.Paragraph(emptyList()))), open("<p></p>"))
    }

    @Test
    fun `composed and decomposed letters stay apart`() {
        val composed = open("<p>caf\u00E9</p>")
        val decomposed = open("<p>cafe\u0301</p>")
        assertNotEquals(composed, decomposed)
        assertEquals("<p>cafe\u0301</p>", NoteHtmlSerializer.serializeForSave(decomposed))
    }

    @Test
    fun `builds the model`() {
        val html = "<h2>Title</h2><p><strong>bold <em>both</em></strong><em> it</em><br>next</p>" +
            "<ol><li><p>one</p></li><li><p></p></li></ol><ul><li><p>&amp;lt; &lt;&nbsp;\"'</p></li></ul><p><strong>a<br>b</strong></p>"
        assertEquals(
            listOf(
                EditableBlock.Heading(HeadingLevel.TWO, listOf(Text("Title"))),
                EditableBlock.Paragraph(
                    listOf(
                        Text("bold ", setOf(BOLD)), Text("both", setOf(BOLD, ITALIC)), Text(" it", setOf(ITALIC)),
                        HardBreak(), Text("next"),
                    ),
                ),
                EditableBlock.ItemList(ListKind.ORDERED, listOf(EditableListItem(listOf(Text("one"))), EditableListItem(emptyList()))),
                EditableBlock.ItemList(ListKind.BULLET, listOf(EditableListItem(listOf(Text("&lt; <\u00A0\"'"))))),
                EditableBlock.Paragraph(listOf(Text("a", setOf(BOLD)), HardBreak(setOf(BOLD)), Text("b", setOf(BOLD)))),
            ),
            open(html).blocks,
        )
    }
}
