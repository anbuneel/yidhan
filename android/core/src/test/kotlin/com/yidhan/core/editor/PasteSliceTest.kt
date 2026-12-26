package com.yidhan.core.editor

import com.yidhan.core.notehtml.NoteHtmlSerializer
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Pastes the web's corpus does not hold, or that Android reduces because its editor holds less. */
class PasteSliceTest {
    private fun html(html: String) = saved(Typist("<p></p>").paste(html = html))
    private fun text(text: String) = saved(Typist("<p></p>").paste(text = text))
    private fun link(href: String, text: String) = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"$href\">$text</a>"
    private fun saved(typist: Typist) = NoteHtmlSerializer.serializeForSave(typist.engine.document)
        .also { assertTrue(openNote(it) is NoteOpening.Editable, it) }

    // Where a paste must do nothing, or bring nothing with it

    @Test
    fun `an empty paste changes nothing, over a selection too`() {
        for ((html, text) in listOf(null to null, null to "", " \n" to null, "<img src=x>" to null, "<script>a</script>" to "", "<style>p{}</style>" to null)) {
            val typist = Typist("<p>abc</p>").select(1, 2).paste(html, text)
            assertEquals("<p>abc</p>", typist.html, "$html, $text")
            assertEquals(EditorSave.Unchanged, typist.session.takeSave())
            assertTrue(!typist.engine.canUndo)
        }
    }

    @Test
    fun `nothing outside the subset is stored, and its words are kept`() {
        assertEquals("<p>a link, x, red</p>", html("<p>a <a href=\"javascript:alert(1)\">link</a>, <a href=\"file:///x\">x</a>, <font color=\"red\">red</font></p>"))
        assertEquals("<blockquote><p>said</p></blockquote><hr><p>after</p>", html("<blockquote class=\"x\"><p>said</p></blockquote><hr><p style=\"text-align:center\">after</p>"))
        assertEquals("<p>&lt;b&gt; &amp;amp; x</p>", html("&lt;b&gt; &amp;amp; <custom-tag onload=\"x\">x</custom-tag>"))
        assertEquals("<ol><li><p>a</p></li></ol><p>more</p><ol><li><p>b</p></li></ol><p></p>", html("<ol><li><p>a</p><p>more</p></li><li>b</li></ol>"))
    }

    @Test
    fun `a pasted code block keeps its lines`() {
        assertEquals("<pre><code>if x:\n  y\n\nz\n</code></pre><p>after</p>", html("<pre><code>if x:\n  y\n\nz\n</code></pre><p>after</p>"))
        assertEquals("<pre><code>a\nb</code></pre><p></p>", html("<pre>a<br>b</pre>"))
        assertEquals("<ul><li><p>a<br>b</p></li></ul><p></p>", html("<ul><li><pre>a\nb</pre></li></ul>"), "in an item it is text (K8-5)")
        assertEquals("<p>a:</p><pre><code>x = 1\ny *= 2</code></pre><p></p>", text("a:\n\n```py\nx = 1\ny *= 2\n```"))
    }

    @Test
    fun `a rule for marks does not run on code`() {
        assertEquals("<p>call <code>__init__</code> now</p>", html("<p>call <code>__init__</code> now</p>"))
        assertEquals("<p>call <strong>init</strong> now</p>", html("<p>call __init__ now</p>"))
    }

    @Test
    fun `a paste over a selection keeps the words when it brings an unreadable depth`() {
        val deep = "<div>".repeat(3000) + "deep <b>words</b>" + "</div>".repeat(3000)
        assertEquals("<p>deep words</p>", html(deep))
    }

    // Nested lists

    /** The web's own results, from its editor on headless Tiptap (2026-12-26). */
    @Test
    fun `a pasted list keeps the lists nested in it`() {
        val nested = "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li><li><p>c</p></li></ul>"
        assertEquals("$nested<p></p>", html("<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>"))
        assertEquals("$nested<p></p>", html("<ul><li>a</li><ul><li>b</li></ul><li>c</li></ul>"), "Google Docs puts the list beside the item")
        assertEquals("<ul><li><p>b</p></li></ul><ul><li><p>c</p></li></ul><p></p>", html("<ul><li><ul><li>b</li></ul></li><li>c</li></ul>"), "an item with no words")
        fun into(note: String, at: Int, html: String) = saved(Typist(note).at(at).paste(html = html))
        val paste = "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>"
        assertEquals("<p>xa</p><ul><li><p>b</p></li></ul><ul><li><p>cy</p></li></ul><p></p>", into("<p>xy</p>", 1, paste))
        assertEquals(
            "<ul><li><p>o</p><ul><li><p>xa</p><ul><li><p>b</p></li></ul></li><li><p>cy</p></li></ul></li></ul><p></p>",
            into("<ul><li><p>o</p><ul><li><p>xy</p></li></ul></li></ul><p></p>", 3, paste),
        )
        assertEquals(
            "<ul><li><p>xa</p></li></ul><ol><li><p>r</p></li><li><p>sy</p></li><li><p>z</p></li></ol><p></p>",
            into("<ul><li><p>xy</p></li><li><p>z</p></li></ul><p></p>", 1, "<ul><li>a</li></ul><ol><li>r</li><li>s</li></ol>"),
        )
        assertEquals(
            "<ul><li><p>xa</p><ul><li><p>by</p></li></ul><ul><li><p>k</p></li></ul></li></ul><p></p>",
            into("<ul><li><p>xy</p><ul><li><p>k</p></li></ul></li></ul><p></p>", 1, "<ul><li>a<ul><li>b</li></ul></li></ul>"),
        )
        // The web puts the last paragraph inside the outer item, which holds one paragraph here.
        assertEquals(
            "<ul><li><p>o</p><ul><li><p>xa</p></li></ul></li><li><p>ty</p></li></ul><p></p>",
            into("<ul><li><p>o</p><ul><li><p>xy</p></li></ul></li></ul><p></p>", 3, "<ul><li>a</li></ul><p>t</p>"),
        )
    }

    @Test
    fun `HTML copied in the web's editor keeps its spaces, its list and its stars`() {
        fun context(list: String) = "[&quot;$list&quot;,null,&quot;listItem&quot;,null]"
        assertEquals("<ol><li><p>b &nbsp;c&nbsp;</p></li></ol><p></p>", html("<p data-pm-slice=\"1 1 ${context("orderedList")}\">b  c </p>"))
        assertEquals("<ul><li><p>b</p></li></ul><p></p>", html("<meta charset='utf-8'><p data-pm-slice='1 1 [\"bulletList\",null,\"listItem\",null]'>b</p>"))
        assertEquals("<ol><li><p>b</p></li><li><p>c</p></li></ol><p></p>", html("<li data-pm-slice=\"2 2 [&quot;orderedList&quot;,null]\"><p>b</p></li><li><p>c</p></li>"))
        assertEquals("<p>*b* a</p>", html("<p data-pm-slice=\"1 1 []\">*b* a</p>"))
        // Into the middle of a paragraph the words go alone.
        assertEquals("<p>xby</p>", saved(Typist("<p>xy</p>").at(1).paste(html = "<p data-pm-slice=\"1 1 ${context("orderedList")}\">b</p>")))
    }

    // Marks and links

    @Test
    fun `a paste keeps the web's marks, and code keeps no other`() {
        assertEquals(
            "<p><s>a</s> <s>b</s> <u>c</u> <s><u>d</u></s> <mark>e</mark> <code>f</code> <code>g</code></p>",
            html("<p><del>a</del> <strike>b</strike> <u>c</u> <span style=\"text-decoration: underline line-through\">d</span> <mark style=\"background: red\" data-color=\"red\">e</mark> <b><code>f</code></b> <code><i>g</i></code></p>"),
        )
        assertEquals("<p><mark>a</mark> <em>b</em>, <strong>c</strong> 1 == 2</p>", text("==a== _b_, __c__ 1 == 2"))
        assertEquals("<p>see ${link("https://a.example/x?a=1&amp;b", "docs")}, <s>this</s> and <code>that</code></p>", text("see [docs](https://a.example/x?a=1&b), ~~this~~ and `that`"))
    }

    @Test
    fun `a pasted link keeps an address the web keeps, trimmed, and its words lose any other`() {
        assertEquals("<p>${link("https://a.example", "a")} ${link("/b", "b")} c d</p>", html("<p><a href=\" https://a.example \" class=\"x\" onclick=\"x()\">a</a> <a href=\"/b\">b</a> <a href=\" java&#10;script:x\">c</a> <a name=\"x\">d</a></p>"))
    }

    @Test
    fun `an address over selected words links them, and any other text replaces them`() {
        fun over(text: String?, html: String? = null) = Typist("<p>one two</p>").select(0, 3).paste(html, text)
        val linked = over("https://a.example/x")
        assertEquals("<p>${link("https://a.example/x", "one")} two</p>", linked.html)
        assertEquals(TextSelection(0, 3), linked.selection)
        assertEquals("<p>one two</p>", linked.undo().html)
        assertEquals("<p>${link("mailto:a@example.com", "one")} two</p>", over(null, "<p>a@example.com</p>").html)
        assertEquals("<p>see ${link("https://a.example", "https://a.example")} two</p>", over("see https://a.example").html)
        assertEquals("<p>javascript:x two</p>", over("javascript:x").html)
        assertEquals("<p>x${link("https://a.example", "https://a.example")}</p>", Typist("<p>x</p>").at(1).paste(text = "https://a.example").html)
    }

    @Test
    fun `an address in a pasted code block stays plain text`() =
        assertEquals("<pre><code>GET https://a.example/__x__</code></pre><p></p>", html("<pre>GET https://a.example/__x__</pre>"))

    @Test
    fun `a paste from another note's editor keeps each link's own address`() {
        val from = Typist("<p>${link("https://a.example", "a")} ${link("https://b.example", "b")}</p>").select(0, 3)
        val into = Typist("<p>${link("https://c.example", "c")}</p>")
        assertEquals("<p>${link("https://c.example", "c")}${link("https://a.example", "a")} ${link("https://b.example", "b")}</p>", from.copyTo(into, 1).html)
        // The same for a slice made for one editor and pasted in the other.
        val slice = PasteSlice.of("<a href=\"https://a.example\">a</a>", null, from.engine.pasteMarks(TextSelection(0)))
        val other = Typist("<p>${link("https://c.example", "c")} </p>".replace(" </p>", "</p>"))
        other.engine.paste(slice, TextSelection(0))
        assertEquals("<p>${link("https://a.example", "a")}${link("https://c.example", "c")}</p>", other.html)
    }

    // Line ends and characters

    @Test
    fun `windows line ends never reach the note, in text, Markdown and code`() {
        assertEquals("<p>a</p><p>b</p><p>c</p>", text("a\r\nb\r\n\r\nc"))
        assertEquals("<h1>T</h1><ul><li><p>a</p></li><li><p>b</p></li></ul><p>c</p>", text("# T\r\n\r\n- a\r\n- b\r\n\r\nc"))
        assertEquals("<pre><code>a\nb</code></pre><p></p>", html("<pre>a\r\nb</pre>"))
        assertTrue('\r' !in Typist("<p></p>").paste(text = "a\r\nb\rc").buffer.text)
    }

    @Test
    fun `half an emoji is replaced, so the note can still be saved`() {
        assertEquals("<p>a\uFFFDb \uD83D\uDC4D</p>", text("a\uD83Db \uD83D\uDC4D"))
        assertEquals("<p>\uFFFDb</p>", html("<p>\uDC4Db</p>"))
    }

    // Markdown

    @Test
    fun `Markdown rules, and what only looks like one`() {
        assertEquals("<p>see docs</p>", text("see [docs](javascript:x)"))
        assertEquals("<p>a</p><hr><p>b</p>", text("a\n\n---\n\nb"))
        assertEquals("<p><strong>a</strong></p><p>---- b</p><p>--- c</p>", text("**a**\n\n---- b\n\n--- c"))
    }

    @Test
    fun `Markdown headings, lists, quotes and marks`() {
        assertEquals(
            "<h1>One</h1><h3>Three</h3><p>Four</p><p>text <strong><em>all</em></strong></p><ol><li><p>a</p></li><li><p>b</p></li></ol><blockquote><p>said</p></blockquote><p></p>",
            text("# One\n### Three\n#### Four\n\ntext ***all***\n\n1. a\n2. b\n\n> said"),
        )
        assertEquals("<p>raw <strong>html</strong></p><h2>then</h2><p></p>", text("<p>raw <b>html</b></p>\n\n## then"))
    }

    @Test
    fun `plain text pasted as plain text is not Markdown`() {
        val typist = Typist("<p></p>")
        typist.at(typist.engine.paste(PasteSlice.ofPlainText("# a\n- b", PasteMarks()), TextSelection(0)).end)
        assertEquals("<p># a</p><p>- b</p>", typist.html)
    }

    @Test
    fun `a very long list and a very long line paste`() {
        val list = (1..5000).joinToString("\n") { "- item $it" }
        assertTrue(text(list).endsWith("<li><p>item 5000</p></li></ul><p></p>"))
        val line = "word *it* ".repeat(20_000)
        assertTrue(text(line).startsWith("<p>word <em>it</em> word"))
    }

    /** The JVM does not show this: there a matcher does not copy the text. `OneMatcher.kt` says why. */
    @Test
    fun `no rule makes a matcher for each match, which on Android copies the text each time`() {
        for (name in listOf("editor/PasteSlice", "editor/PasteMarkdown", "export/WebMarkdown")) {
            val source = File("src/main/kotlin/com/yidhan/core/$name.kt").readText()
            assertEquals(emptyList(), Regex("""\.findAll\(|[A-Z_]{2,}\.replace\([^)]*\) *\{""").findAll(source).map { it.value }.toList(), name)
        }
    }

    // Copy

    @Test
    fun `copied words are plain text, with list markers and the title`() {
        val note = "<h1>H</h1><ul><li><p>a<br><strong>b</strong></p></li></ul><ol><li><p>c</p></li><li><p>d &amp; e</p></li></ol><p></p>"
        assertEquals("T\n\nH\n• a\nb\n1. c\n2. d & e", Typist(note).session.copyText("T"))
        assertEquals("Untitled\n\n", Typist("<p></p>").session.copyText(""))
        val nested = "<ol><li><p>a</p><ul><li><p>b</p><ol><li><p>c</p></li></ol></li></ul></li><li><p>d</p></li></ol><p></p>"
        assertEquals("T\n\n1. a\n  • b\n    1. c\n2. d", Typist(nested).session.copyText("T"))
    }
}
