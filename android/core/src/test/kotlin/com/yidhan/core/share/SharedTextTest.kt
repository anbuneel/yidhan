package com.yidhan.core.share

import com.yidhan.core.notehtml.NoteHtmlParser
import kotlin.test.Test
import kotlin.test.assertEquals

class SharedTextTest {
    private fun text(html: String, title: String = "T") = SharedText.of(title, NoteHtmlParser.parse(html))

    @Test
    fun `a note of any kind is copied with its lists, quotes and code, and no link's address`() {
        assertEquals("T\n\nH\n• a\nb\n1. c\n2. d & e", text("<h1>H</h1><ul><li><p>a</p></li></ul><p>b</p><ol><li><p>c</p></li><li><p>d &amp; e</p></li></ol><p></p>"))
        assertEquals(
            "T\n\n[x] a\n  • b\n> one\n> two\n---\nif (x) {\n\ty\n}\nsee this",
            text(
                "<ul data-type=\"taskList\"><li data-type=\"taskItem\" data-checked=\"true\"><div><p>a</p><ul><li><p>b</p></li></ul></div></li></ul>" +
                    "<blockquote><p>one<br>two</p></blockquote><hr><pre><code>if (x) {\n\ty\n}</code></pre><p>see <a href=\"https://example.test/secret\">this</a></p>",
            ),
        )
        assertEquals("Untitled\n\n", text("<p></p>", title = ""))
    }
}
