package com.yidhan.core.notehtml

import com.yidhan.core.notehtml.NoteInline.Element
import com.yidhan.core.notehtml.NoteInline.HardBreak
import com.yidhan.core.notehtml.NoteInline.Text
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

private fun parse(html: String) = NoteHtmlParser.parse(html).blocks

private fun p(vararg content: NoteInline) = Paragraph(content = content.toList())

private fun p(text: String) = p(Text(text))

private fun style(value: String) = listOf(HtmlAttribute("style", value))

/** Every piece of display text, in order, marks ignored. */
internal fun allText(blocks: List<NoteBlock>): String = blocks.joinToString("|") { block ->
    when (block) {
        is Paragraph -> InlineRun.plainText(block.content)
        is Heading -> InlineRun.plainText(block.content)
        is LooseInline -> InlineRun.plainText(block.content)
        is Blockquote -> allText(block.blocks)
        is Container -> allText(block.blocks)
        is CodeBlock -> block.text
        is HorizontalRule -> "—"
        is BulletList -> block.items.joinToString("|") { allText(it.blocks) }
        is OrderedList -> block.items.joinToString("|") { allText(it.blocks) }
        is TaskList -> block.items.joinToString("|") { allText(it.blocks) }
    }
}

/** The brief's "Not": unknown HTML is shown as text or dropped by the sanitizer's rules, never run. */
class UnsafeHtmlTest {
    @Test
    fun `script, style, iframe and the rest of the sanitizer's list go with their content`() {
        val blocks = parse(
            "<p>Before.</p><script>alert('ran')</script><style>p { color: red; }</style>" +
                "<iframe src=\"https://example.com\">frame</iframe><svg><text>drawn</text></svg>" +
                "<math><mi>x</mi></math><template><p>hidden</p></template><noscript>no script</noscript>" +
                "<video src=\"https://example.com/v.mp4\">video</video><p>After.</p>",
        )
        assertEquals(listOf(p("Before."), p("After.")), blocks)
    }

    @Test
    fun `dropped elements leave nothing inside a line or a code block either`() {
        assertEquals(listOf(p(Text("a"), Text("b"))), parse("<p>a<script>alert(1)</script>b</p>"))
        assertEquals(listOf(p(Text("a"), Text("b"))), parse("<p>a<img src=\"https://example.com/x.png\" onerror=\"alert(1)\">b</p>"))
        assertEquals("ab", assertIs<CodeBlock>(parse("<pre><code>a<script>alert(1)</script>b</code></pre>").single()).text)
    }

    @Test
    fun `an image or other media between blocks leaves no block behind`() {
        assertEquals(listOf(p("a"), p("b")), parse("<p>a</p><img src=\"https://example.com/x.png\"><embed src=\"x\"><link rel=\"stylesheet\" href=\"x\"><p>b</p>"))
    }

    @Test
    fun `handlers, classes and unknown attributes never reach the model`() {
        assertEquals(
            listOf(Paragraph(style("text-align: center;"), listOf(Text("Text")))),
            parse("<p onclick=\"alert(1)\" onmouseover=\"x()\" class=\"big\" data-x=\"1\" id=\"i\" style=\"text-align: center;\">Text</p>"),
        )
    }

    @Test
    fun `unknown tags keep their text`() {
        assertEquals(listOf(Container("custom-block", blocks = listOf(LooseInline(listOf(Text("Words")))))), parse("<custom-block>Words</custom-block>"))
        assertEquals("An unknown inline tag.", allText(parse("<p>An <blink>unknown inline</blink> tag.</p>")))
        assertEquals("Inside a section.", allText(parse("<section><p>Inside a section.</p></section>")))
    }

    @Test
    fun `elements the sanitizer unwraps keep their text`() {
        assertEquals("form words", allText(parse("<form>form words</form>")))
        assertEquals("fallback", allText(parse("<object data=\"https://example.com\">fallback</object>")))
        assertEquals("typed", allText(parse("<textarea>typed</textarea>")))
    }

    @Test
    fun `markup in text stays text and decodes once`() {
        assertEquals(listOf(p("<script>alert(1)</script>")), parse("<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>"))
        assertEquals(listOf(p("&lt;b&gt;")), parse("<p>&amp;lt;b&amp;gt;</p>"))
    }

    @Test
    fun `comments and doctypes show nothing`() {
        assertEquals(listOf(p("a"), p("b")), parse("<!doctype html><p>a</p><!-- a note --><p>b</p>"))
    }
}

class EdgeDocumentTest {
    @Test
    fun `an empty note has no blocks`() {
        assertEquals(emptyList(), parse(""))
        assertEquals(emptyList(), parse("  \n "))
    }

    @Test
    fun `empty paragraphs are kept`() = assertEquals(List(3) { p() }, parse("<p></p><p></p><p></p>"))

    @Test
    fun `whitespace between blocks is dropped, a non-breaking space is not`() {
        assertEquals(listOf(p("a"), p("b")), parse("<p>a</p>\n  <p>b</p>\n"))
        assertEquals(listOf(p("a"), LooseInline(listOf(Text("\u00a0")))), parse("<p>a</p>\u00a0"))
    }

    @Test
    fun `malformed HTML loses no text`() {
        val text = allText(parse("<p>Unclosed paragraph<p>Second <strong>bold <em>both</p>Loose text at the end<h2>Unclosed heading<blockquote>Quote with no paragraph</div></span>"))
        for (words in listOf("Unclosed paragraph", "Second", "bold", "both", "Loose text at the end", "Unclosed heading", "Quote with no paragraph")) {
            assertTrue(words in text, "lost: $words in $text")
        }
    }

    @Test
    fun `a block inside an unclosed inline element stays a block`() {
        // The parser reopens <strong> after the paragraph, so "after" and the heading sit inside it.
        assertEquals(
            Container("strong", blocks = listOf(LooseInline(listOf(Text("after"))), Heading(2, content = listOf(Text("Heading"))))),
            parse("<p><strong>bold</p>after<h2>Heading</h2>").last(),
        )
    }

    @Test
    fun `fragments do not throw`() {
        for (html in listOf("<p>", "</p>", "<p><strong>", "<<p>>", "<p a=\"", "<ul><li>", "<pre><code>", "<blockquote><blockquote>", "&", "&#xD800;", "<br/>")) parse(html)
    }

    @Test
    fun `very deep nesting keeps its text and does not overflow the stack`() {
        for (tag in listOf("blockquote", "span", "div")) {
            assertTrue("deep" in allText(parse("<$tag>".repeat(20_000) + "deep" + "</$tag>".repeat(20_000))), tag)
        }
    }

    @Test
    fun `Unicode is kept as stored`() {
        val words = "caf\u00e9 cafe\u0301 \uD83D\uDC69\u200D\uD83D\uDC67 \u05E9\u05DC\u05D5\u05DD"
        assertEquals(listOf(p(words)), parse("<p>$words</p>"))
    }

    @Test
    fun `a long note parses`() = assertEquals(5000, parse("<p>Paragraph text.</p><h2>Heading</h2>".repeat(2500)).size)
}

class NoteTextAlignTest {
    @Test
    fun `the four values`() {
        val expected = mapOf(
            "text-align: left;" to NoteTextAlign.LEFT, "text-align: center;" to NoteTextAlign.CENTER,
            "text-align: right;" to NoteTextAlign.RIGHT, "text-align: justify;" to NoteTextAlign.JUSTIFY,
            "text-align:center" to NoteTextAlign.CENTER, "  TEXT-ALIGN : Right ;  " to NoteTextAlign.RIGHT,
        )
        for ((style, align) in expected) assertEquals(align, NoteTextAlign.of(style, "p"), style)
    }

    @Test
    fun `any other style is ignored`() {
        val others = listOf(
            "text-align: start;", "text-align: end;", "text-align: centre;", "text-align: center; color: red;",
            "color: red;", "text-align: center;;", "text-align: center !important;", "", "text-align:",
        )
        for (style in others) assertNull(NoteTextAlign.of(style, "p"), style)
        assertNull(NoteTextAlign.of(null, "p"))
    }

    @Test
    fun `only the sanitizer's tags take alignment`() {
        for (tag in listOf("p", "h1", "h2", "h3", "blockquote")) assertEquals(NoteTextAlign.CENTER, NoteTextAlign.of("text-align: center;", tag), tag)
        for (tag in listOf("h4", "h5", "h6", "pre", "li", "div")) assertNull(NoteTextAlign.of("text-align: center;", tag), tag)
    }
}

class BlockNodeTest {
    @Test
    fun `paragraphs and hard breaks`() {
        assertEquals(listOf(p(Text("One"), HardBreak(), Text("Two")), p(Text("Ends"), HardBreak())), parse("<p>One<br>Two</p><p>Ends<br></p>"))
    }

    @Test
    fun `headings keep their level, 1 to 6`() {
        assertEquals((1..6).map { Heading(it, content = listOf(Text("H"))) }, parse((1..6).joinToString("") { "<h$it>H</h$it>" }))
    }

    @Test
    fun `a blockquote holds blocks`() {
        assertEquals(listOf(Blockquote(blocks = listOf(p("a"), p("b")))), parse("<blockquote><p>a</p><p>b</p></blockquote>"))
    }

    @Test
    fun `a rule`() = assertEquals(listOf(p("a"), HorizontalRule(), p("b")), parse("<p>a</p><hr><p>b</p>"))

    @Test
    fun `code keeps its whitespace and decodes entities once`() {
        assertEquals(
            listOf(CodeBlock(text = "f() {\n\treturn `<p>`;\n}\n\n    four\n&lt; stays")),
            parse("<pre><code>f() {\n\treturn `&lt;p&gt;`;\n}\n\n    four\n&amp;lt; stays</code></pre>"),
        )
    }

    @Test
    fun `code without a code element, and markup inside code`() {
        assertEquals(listOf(CodeBlock(codeAttributes = null, text = "a  b\n  c")), parse("<pre>a  b\n  c</pre>"))
        assertEquals("one\ntwo three", assertIs<CodeBlock>(parse("<pre><code>one<br>two <strong>three</strong></code></pre>").single()).text)
    }

    @Test
    fun `lists, nested lists and text outside an item`() {
        assertEquals(
            listOf(
                BulletList(items = listOf(ListItem(blocks = listOf(p("a"), OrderedList(items = listOf(ListItem(blocks = listOf(p("b"))))))))),
            ),
            parse("<ul><li><p>a</p><ol><li><p>b</p></li></ol></li></ul>"),
        )
        assertEquals("stray|item", allText(parse("<ul>stray<li><p>item</p></li></ul>")))
    }

    @Test
    fun `task items read their state, box and content`() {
        val box = "<label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label>"
        val list = assertIs<TaskList>(
            parse(
                "<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\">$box<div><p>Done</p></div></li>" +
                    "<li data-checked=\"false\" data-type=\"taskItem\"><div><p>Open</p></div></li></ul>",
            ).single(),
        )
        assertEquals(listOf(true, false), list.items.map { it.isChecked })
        assertEquals("Done|Open", allText(listOf(list)))
        assertEquals(listOf("type", "checked", "disabled"), list.items[0].checkboxAttributes?.map { it.name })
        assertNull(list.items[1].checkboxAttributes)
    }

    @Test
    fun `marks keep their tag, order and allowed attributes`() {
        assertEquals(
            listOf(
                p(
                    Element(InlineMark(InlineMark.Kind.BOLD, "strong"), listOf(Element(InlineMark(InlineMark.Kind.ITALIC, "em"), listOf(Text("both"))))),
                    Element(InlineMark(InlineMark.Kind.LINK, "a", listOf(HtmlAttribute("href", "https://example.com"))), listOf(Text("link"))),
                ),
            ),
            parse("<p><strong><em>both</em></strong><a href=\"https://example.com\" title=\"t\">link</a></p>"),
        )
    }
}

class InlineRunTest {
    private val bold = InlineMark(InlineMark.Kind.BOLD, "strong")

    @Test
    fun `whitespace collapses as the web editor loads it`() {
        assertEquals("a b", InlineRun.plainText(listOf(Text("  a \n\t b  "))))
        assertEquals("a b", InlineRun.plainText(listOf(Text("a "), Element(bold, listOf(Text(" b"))), Text(" "))))
        assertEquals("a\nb", InlineRun.plainText(listOf(Text("a"), HardBreak(), Text(" b"))))
    }

    @Test
    fun `non-breaking spaces stay`() = assertEquals("\u00a0a\u00a0\u00a0b\u00a0", InlineRun.plainText(listOf(Text("\u00a0a\u00a0\u00a0b\u00a0"))))

    @Test
    fun `runs carry their marks, outermost first`() {
        val italic = InlineMark(InlineMark.Kind.ITALIC, "em")
        assertEquals(
            listOf(InlineRun("plain "), InlineRun("both", listOf(bold, italic)), InlineRun("\n", isHardBreak = true)),
            InlineRun.runs(listOf(Text("plain "), Element(bold, listOf(Element(italic, listOf(Text("both"))))), HardBreak())),
        )
    }
}
