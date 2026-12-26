package com.yidhan.core.library

import com.yidhan.core.crypto.NoteText
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class NotePreviewTest {
    private fun shown(title: String, content: String) = NotePreview.of(NoteText(title, content)).let { it.title to it.text }

    @Test
    fun `markup is never preview text, and a title is shown as stored`() {
        assertEquals("T" to "Safe <b> text", shown("T", "<p>Safe &lt;b&gt; text</p><script>alert(1)</script>"))
        val title = "a < b & c <script>x</script> &amp;"
        assertEquals(title to "Body", shown(title, "<p>Body</p>"))
    }

    @Test
    fun `an untitled note shows its first line and previews from the second`() {
        assertEquals("Heading line" to "Body text", shown("", "<h2>Heading line</h2><p>Body <strong>text</strong></p>"))
        assertEquals("Line one" to "Line two", shown("", "<p>Line one<br>Line two</p>"))
        assertEquals("First" to "• Second", shown("", "<ul><li><p>First</p></li><li><p>Second</p></li></ul>"))
        assertEquals("Only line" to "", shown("", "<p>Only line</p>"))
    }

    @Test
    fun `an empty note says so`() {
        for (empty in listOf("", "<p></p>", "<p> </p>", "<p>&nbsp;</p>", "<hr>")) {
            assertEquals("Untitled" to "No content", shown("", empty))
            assertEquals("T" to "No content", shown("T", empty))
        }
    }

    @Test
    fun `one block to a line, with list items marked`() {
        val html = "<p>Vision</p><ul><li><p>Beautiful UI</p><ul><li><p>Nested</p></li></ul></li></ul><ol><li><p>One</p></li><li><p>Two</p></li></ol>" +
            "<pre><code>a\n\nb</code></pre><ul data-type=\"taskList\"><li data-checked=\"true\"><label><input type=\"checkbox\" checked></label><div><p>Task</p></div></li></ul>"
        assertEquals("Vision\n• Beautiful UI\n• Nested\n1. One\n2. Two\na\nb\n• Task", shown("To do", html).second)
        assertEquals("Quote\nSecond", shown("T", "<blockquote><p>Quote</p><p>Second</p></blockquote>").second)
    }

    @Test
    fun `long text is cut at its limits, on whole characters`() {
        val words = List(120) { "words" }.joinToString(" ")
        val (title, text) = shown("", "<p>$words</p><p>$words</p>")
        assertTrue(title.endsWith("words…") && title.length <= NotePreview.FIRST_LINE_MAX + 1, title)
        assertEquals(words.take(NotePreview.TEXT_MAX) + "...", text)
        assertEquals(8, shown("T", (1..20).joinToString("") { "<p>Line $it</p>" }).second.lines().size)
        // No spaces, and an emoji across the limit.
        val emoji = "a" + "\uD83D\uDE00".repeat(60)
        assertEquals("a" + "\uD83D\uDE00".repeat(39) + "…", shown("", "<p>$emoji</p>").first)
    }

    @Test
    fun `a very long note is read from its start only`() {
        val (_, text) = shown("T", "<p>Start</p><p>" + "x".repeat(500_000 - 30) + "</p>")
        assertTrue(text.startsWith("Start\nxxx") && text.length <= NotePreview.TEXT_MAX + 3)
    }
}
