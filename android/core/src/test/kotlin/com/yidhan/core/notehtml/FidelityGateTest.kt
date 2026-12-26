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
    fun `an item of several blocks in any form but the web's is read-only`() {
        val html = "<ul><li><p>a</p><p>b</p></li></ul><p></p>"
        open(html)
        assertReadOnly(
            // An item starts with a paragraph. The web's editor puts one there on its next load.
            "<ul><li><h2>h</h2><p>a</p></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><hr><p>a</p></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><blockquote><p>q</p></blockquote></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><pre><code>x</code></pre></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><p>a</p><ul><li></li></ul></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><p>a</p><blockquote><ul><li><h1>b</h1></li></ul></blockquote></li></ul><p></p>" to LIST_ITEM_CONTENT,
            "<ul><li><p>a</p>b</li></ul><p></p>" to LOOSE_CONTENT,
            "<ul><li><p>a</p><p>b</p> </li></ul><p></p>" to NOT_STORED_FORM,
            "<ul><li><p>a</p>\n<p>b</p></li></ul><p></p>" to NOT_STORED_FORM,
            "<ul><li><p>a</p><!-- x --><p>b</p></li></ul><p></p>" to NOT_STORED_FORM,
            "<ul><li><p>a</p><p class=\"x\">b</p></li></ul><p></p>" to NOT_STORED_FORM,
            "<ul><li><p>a</p><p style=\"color: red\">b</p></li></ul><p></p>" to ATTRIBUTE,
            "<ul><li><p>a</p><blockquote></blockquote></li></ul><p></p>" to NOT_STORED_FORM,
            "<ul><li><p>a</p><pre>x</pre></li></ul><p></p>" to NOT_STORED_FORM,
            "<ul><li><p>a</p><h4>b</h4></li></ul><p></p>" to HEADING_LEVEL,
            "<ul><li><p>a</p><div><p>b</p></div></li></ul><p></p>" to OTHER_ELEMENT,
            "${checklist(task("a", true, "<h4>b</h4>"))}<p></p>" to HEADING_LEVEL,
            // The second paragraph is not in the item's `div`.
            checklist(task("a", true)).replace("</div>", "</div><p>b</p>") to NOT_STORED_FORM,
        )
    }

    @Test
    fun `an alignment the web's editor would not write is read-only`() {
        for (style in listOf("text-align:center;", "text-align: center", "TEXT-ALIGN: center;", "text-align: CENTER;", " text-align: center;", "text-align:  center;", "text-align: start;", "text-align: center; color: red;")) {
            assertReadOnly("<p style=\"$style\">a</p>" to TEXT_ALIGN, "<ul><li><p>a</p><h2 style=\"$style\">b</h2></li></ul><p></p>" to TEXT_ALIGN)
        }
        assertReadOnly(
            "<p style=\"\">a</p>" to ATTRIBUTE,
            "<p style=\"color: red;\">a</p>" to ATTRIBUTE,
            "<p style='text-align: center;'>a</p>" to NOT_STORED_FORM,
            "<ul style=\"text-align: center;\"><li><p>a</p></li></ul><p></p>" to ATTRIBUTE,
            "<ul><li style=\"text-align: center;\"><p>a</p></li></ul><p></p>" to ATTRIBUTE,
            "<pre style=\"text-align: center;\"><code>a</code></pre><p></p>" to ATTRIBUTE,
        )
    }

    @Test
    fun `an item opens with anything after its first paragraph, and an alignment with a paragraph or heading`() {
        for (html in listOf(
            "<ul><li><p>a</p><p>b</p><p></p></li><li><p></p><h3>c</h3></li></ul><p></p>",
            "<ul><li><p>a</p><blockquote><p>q</p><blockquote><hr></blockquote></blockquote></li></ul><p></p>",
            "<ol><li><p>a</p><pre><code>x\n\ty</code></pre><hr></li></ol><p></p>",
            "<ul><li><p>a</p><ul><li><p>b</p><hr></li></ul><p>c</p><ul><li><p>d</p></li></ul></li></ul><p></p>",
            "<ul><li><p>a</p><blockquote><p>q</p>${checklist(task("b", true, "<p>c</p>"))}</blockquote></li></ul><p></p>",
            "${checklist(task("a", true, "<p>b</p><blockquote><p>q</p></blockquote>"), task("c"))}<p></p>",
            "<blockquote><ul><li><p>a</p><blockquote><p>b</p></blockquote></li></ul></blockquote><p></p>",
            "<p style=\"text-align: left;\">a</p><h1 style=\"text-align: center;\">b</h1><h3 style=\"text-align: justify;\"></h3><p style=\"text-align: right;\"></p>",
            "<ol><li><p style=\"text-align: right;\">a</p><p style=\"text-align: center;\">b</p></li></ol><p></p>",
        )) open(html)
    }

    @Test
    fun `one such element anywhere refuses the whole note`() {
        val plain = "<h1>T</h1><p>a <strong>b</strong></p><ul><li><p>c</p></li></ul>"
        open("$plain<p>d</p>")
        assertReadOnly("$plain<p>d <kbd>e</kbd></p>" to OTHER_ELEMENT, "<blockquote>$plain<p>d <kbd>e</kbd></p></blockquote><p></p>" to OTHER_ELEMENT)
    }

    @Test
    fun `a quote, code block or rule the web's editor would not write is read-only`() = assertReadOnly(
        "<blockquote></blockquote><p></p>" to NOT_STORED_FORM,
        "<blockquote>bare</blockquote><p></p>" to LOOSE_CONTENT,
        "<blockquote style=\"text-align: center;\"><p>q</p></blockquote><p></p>" to ATTRIBUTE,
        "<blockquote class=\"x\"><p>q</p></blockquote><p></p>" to NOT_STORED_FORM,
        "<blockquote><p>q</p> </blockquote><p></p>" to NOT_STORED_FORM,
        "<blockquote><h4>q</h4></blockquote><p></p>" to HEADING_LEVEL,
        "<pre>x</pre><p></p>" to NOT_STORED_FORM,
        "<pre><code>x</code>y</pre><p></p>" to NOT_STORED_FORM,
        "<pre style=\"x\"><code>x</code></pre><p></p>" to ATTRIBUTE,
        "<pre><code style=\"x\">x</code></pre><p></p>" to ATTRIBUTE,
        "<pre><code class=\"language-js\">x</code></pre><p></p>" to NOT_STORED_FORM,
        "<pre><code>a<br>b</code></pre><p></p>" to NOT_STORED_FORM,
        "<pre><code><strong>a</strong></code></pre><p></p>" to NOT_STORED_FORM,
        "<pre><code>a\u2028b</code></pre><p></p>" to WHITESPACE,
        "<pre><code>a&#13;b</code></pre><p></p>" to WHITESPACE,
        "<p>a</p><hr/><p>b</p>" to NOT_STORED_FORM,
        "<p>a</p><hr style=\"x\"><p>b</p>" to ATTRIBUTE,
        "${"<blockquote>".repeat(51)}<p>a</p>${"</blockquote>".repeat(51)}<p></p>" to QUOTE_DEPTH,
    )

    @Test
    fun `quotes, code blocks and rules open`() {
        for (html in listOf(
            "<blockquote><p>a</p><p></p><h2>b</h2></blockquote><blockquote><blockquote><p>c</p></blockquote><p>d</p></blockquote><p></p>",
            "<blockquote><ul><li><p>a</p><ol><li><p>b</p></li></ol></li></ul><ul><li><p>c</p></li></ul>${checklist(task("d", true))}</blockquote><ul><li><p>e</p></li></ul>",
            "<blockquote><pre><code>x</code></pre><hr></blockquote>",
            "<pre><code></code></pre><pre><code>\n  a &lt;b&gt; &amp;&nbsp;\"c\"\n\n\td \n</code></pre>",
            "<hr><hr><p>a</p><hr>",
            "${"<blockquote>".repeat(50)}<p>a</p>${"</blockquote>".repeat(50)}<p></p>",
        )) open(html)
        assertEquals(listOf(EditableBlock.Code("a\n<b>"), EditableBlock.Rule), open("<pre><code>a\n&lt;b&gt;</code></pre><hr>").blocks)
    }

    private fun link(href: String, text: String = "x") = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"$href\">$text</a>"

    @Test
    fun `a link the web's editor would not write is read-only`() = assertReadOnly(
        "<p>${link("javascript:alert(1)")}</p>" to LINK,
        "<p>${link("java&#10;script:alert(1)")}</p>" to LINK,
        "<p>${link("data:text/html,x")}</p>" to LINK,
        "<p>${link("file:///x")}</p>" to LINK,
        "<p>${link("")}</p>" to LINK,
        "<p>${link(" https://a.example")}</p>" to LINK,
        "<p>${link("https://a.example/<")}</p>" to LINK,
        "<p><a href=\"javascript:alert(1)\">x</a></p>" to LINK,
        "<p><a>x</a></p>" to LINK,
        // Another target, rel or attribute: an import's.
        "<p><a href=\"https://a.example\">x</a></p>" to LINK,
        "<p>${link("https://a.example").replace("_blank", "_self")}</p>" to LINK,
        "<p>${link("https://a.example").replace(" noreferrer", "")}</p>" to LINK,
        "<p>${link("https://a.example").replace("<a ", "<a style=\"color: red\" ")}</p>" to LINK,
        "<p><a href=\"https://a.example\" target=\"_blank\" rel=\"noopener noreferrer\">x</a></p>" to NOT_STORED_FORM,
        "<p>${link("https://a.example").replace("<a ", "<a class=\"x\" ")}</p>" to NOT_STORED_FORM,
        // Raw characters an attribute's value is stored without.
        "<p>${link("https://a.example/?a=1&b=2")}</p>" to NOT_STORED_FORM,
        // One safe link does not open a note with another.
        "<p>${link("https://a.example")}</p><ul><li><p>${link("javascript:alert(1)")}</p></li></ul><p></p>" to LINK,
        // The link is outside every mark, and code holds none.
        "<p><strong>${link("https://a.example")}</strong></p>" to NOT_STORED_FORM,
        "<p>${link("https://a.example", "<code>x</code>")}</p>" to NOT_STORED_FORM,
        "<p>${link("https://a.example", "")}</p>" to NOT_STORED_FORM,
        "<p>${link("https://a.example")}${link("https://a.example")}</p>" to NOT_STORED_FORM,
    )

    @Test
    fun `marks in any form but the web's are read-only`() = assertReadOnly(
        "<p><del>x</del></p>" to NOT_STORED_FORM,
        "<p><strike>x</strike></p>" to NOT_STORED_FORM,
        "<p><u><s>x</s></u></p>" to NOT_STORED_FORM,
        "<p><mark><em>x</em></mark></p>" to NOT_STORED_FORM,
        "<p><strong><code>x</code></strong></p>" to NOT_STORED_FORM,
        "<p><code><em>x</em></code></p>" to NOT_STORED_FORM,
        "<p><mark style=\"background-color: red\">x</mark></p>" to ATTRIBUTE,
        "<p><mark data-color=\"red\">x</mark></p>" to NOT_STORED_FORM,
    )

    @Test
    fun `every mark and link opens`() {
        val a = "https://a.example"
        for (html in listOf(
            "<p><u>x</u> <s>y</s> <code>z</code> <mark>w</mark></p>",
            "<h1><strong>a<em>b<s>c<u>d<mark>e</mark></u></s></em></strong></h1><p></p>",
            "${checklist(task("<u>a</u> <code>*b*</code>", true))}<p></p>",
            "<p>${link(a, "x <strong>y<br>z</strong>")}<strong>w</strong></p>",
            "<p>${link(a, "one")}${link("$a/2", "two")}</p>",
            "<p>${link("$a/?a=1&amp;b=&quot;2&quot;&nbsp;c")} ${link("/notes")} ${link("ftp://x")}</p>",
        )) open(html)
        val content = (open("<p>${link("$a/?a&amp;b", "<u>x</u>")}</p>").blocks.single() as EditableBlock.Paragraph).content
        assertEquals(listOf(Text("x", setOf(EditableMark.UNDERLINE), "$a/?a&b")), content)
    }

    @Test
    fun `unknown tags and attributes are read-only`() = assertReadOnly(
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
        assertEquals(listOf(ListKind.TASK, ListKind.ORDERED), items[1].blocks.map { (it as EditableBlock.ItemList).kind })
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
        // A quote in between does not start the count again.
        val quoted = "${"<ul><li><p>a</p><blockquote><p>q</p>".repeat(MAX_LIST_DEPTH)}${"</blockquote></li></ul>".repeat(MAX_LIST_DEPTH)}"
        open(quoted)
        assertReadOnly("<ul><li><p>a</p>$quoted</li></ul>" to LIST_DEPTH, "<blockquote>$quoted</blockquote>" to QUOTE_DEPTH)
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
