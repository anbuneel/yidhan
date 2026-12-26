package com.yidhan.core.share

import com.yidhan.core.notehtml.InlineRun
import com.yidhan.core.notehtml.NoteHtmlParser
import com.yidhan.core.notehtml.NoteTextAlign
import com.yidhan.core.share.PrintedBlock.Kind
import com.yidhan.core.share.PrintedBlock.Marker
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse

class PrintedBlockTest {
    private fun blocks(html: String) = PrintedBlock.of(NoteHtmlParser.parse(html))

    @Test
    fun `no text is left out, whatever holds it`() {
        val html = "loose<section><p>in a section</p><blockquote><h5>small heading</h5></blockquote></section><pre>plain\n\tcode</pre><hr><p></p>"
        val blocks = blocks(html)
        assertEquals(listOf("loose", "in a section", "small heading", "plain\n\tcode", "", ""), blocks.map { it.text })
        assertEquals(listOf(Kind.Paragraph, Kind.Paragraph, Kind.Paragraph, Kind.Code, Kind.Rule, Kind.Paragraph), blocks.map { it.kind })
        assertEquals(listOf(0, 0, 1, 0, 0, 0), blocks.map { it.quoteDepth })
    }

    @Test
    fun `a list item's marker is on its first block only, and numbers count from 1 in each list`() {
        val blocks = blocks(
            "<ol start=\"5\"><li><p>a</p><p>a2</p><ol><li><p>b</p></li></ol></li><li><p>c</p></li></ol>" +
                "<ul><li><ul><li><p>d</p></li></ul></li><li></li></ul>",
        )
        assertEquals(
            listOf("a" to Marker.Number(1), "a2" to null, "b" to Marker.Number(1), "c" to Marker.Number(2), "" to Marker.Bullet, "d" to Marker.Bullet, "" to Marker.Bullet),
            blocks.map { it.text to it.marker },
        )
        assertEquals(listOf(1, 1, 2, 1, 1, 2, 1), blocks.map { it.listDepth })
    }

    @Test
    fun `a checked task strikes everything in it and nothing after it`() {
        fun task(checked: Boolean, inside: String) =
            "<li data-type=\"taskItem\" data-checked=\"$checked\"><label><input type=\"checkbox\"><span></span></label><div>$inside</div></li>"
        val nested = "<ul data-type=\"taskList\">${task(false, "<p>inner</p>")}</ul>"
        val blocks = blocks("<ul data-type=\"taskList\">${task(true, "<p>done</p>$nested")}${task(false, "<p>open</p>")}</ul>")
        assertEquals(listOf("done" to true, "inner" to true, "open" to false), blocks.map { it.text to it.isStruck })
        assertEquals(listOf(true, false, false), blocks.map { (it.marker as Marker.Checkbox).isChecked })
    }

    @Test
    fun `alignment is kept on paragraphs and headings`() {
        assertEquals(
            listOf(NoteTextAlign.CENTER, NoteTextAlign.RIGHT, null),
            blocks("<h2 style=\"text-align: center\">a</h2><p style=\"text-align: right\">b</p><p>c</p>").map { it.align },
        )
    }

    @Test
    fun `nothing prints a note`() {
        assertFalse("secret" in PrintedBlock(Kind.Paragraph, listOf(InlineRun("secret"))).toString())
    }

    @Test
    fun `a file name keeps any script and drops what a name cannot hold`() {
        assertEquals("திருக்குறள் 👨‍👩‍👧.pdf", NoteShareCopy.fileName("திருக்குறள் 👨‍👩‍👧", "pdf"))
        assertEquals("a b c.pdf", NoteShareCopy.fileName("../a/b:\n\t c\u0000 ", "pdf"))
        assertEquals("Untitled.pdf", NoteShareCopy.fileName(" ./ ", "pdf"))
        assertEquals("x".repeat(49) + "👍.pdf", NoteShareCopy.fileName("x".repeat(49) + "👍👍", "pdf"))
    }
}
