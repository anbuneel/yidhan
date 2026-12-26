package com.yidhan.core.export

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.flag
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.noteId
import java.io.File
import java.time.Instant
import java.time.ZoneOffset
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

class MarkdownExportTest {
    private val time = Instant.parse("2026-12-26T09:30:00Z")
    private val web = Fixtures.read(File("../../tests/contract-fixtures/web-markdown-export.json"))

    private fun note(number: Int, title: String = "Note $number", content: String = "<p>Body $number</p>", tags: List<String> = emptyList()) =
        LibraryNote(noteId(number), LibraryNote.Opened(NoteText(title, content)), tags = tags.map { LibraryTag("id of $it", it) })

    private fun locked(number: Int) = LibraryNote(noteId(number), opened = null, tags = listOf(LibraryTag("t9", "only on a locked note")))

    private fun export(notes: List<LibraryNote>, maxBytes: Int = Int.MAX_VALUE) = MarkdownExporter.export(notes, time, ZoneOffset.UTC, maxBytes)
    private fun ExportFile.text() = bytes().decodeToString()

    // Where it should not fire

    @Test
    fun `a locked note is left out and counted, and alone makes no file`() {
        val export = export(listOf(note(1), locked(2), locked(3)))
        assertEquals("---\n# Note 1\n---\n\nBody 1", export.files.single().text())
        assertEquals(1 to 2, export.noteCount to export.lockedCount)
        assertTrue("2 notes could not be included — they could not be opened on this device." in ExportCopy.lines(export, ExportFormat.MARKDOWN))
        assertEquals(emptyList(), export(listOf(locked(1))).files)
        assertEquals(emptyList(), export(emptyList()).files)
    }

    @Test
    fun `a title never reaches the file's name`() {
        val export = export(listOf(note(1, "../../etc/passwd"), note(2, "a\nb")))
        assertEquals("yidhan-export-2026-12-26-093000.md", export.files.single().name)
        assertTrue("# ../../etc/passwd\n" in export.files.single().text())
    }

    @Test
    fun `a cancelled export stops before the next note`() {
        var checks = 0
        assertFailsWith<InterruptedException> {
            MarkdownExporter.export(List(5, ::note), time) { if (++checks == 3) throw InterruptedException() }
        }
        assertEquals(3, checks)
    }

    // The web's bytes

    @Test
    fun `every stored form in the corpus, and every edge case, becomes the web's Markdown`() {
        val cases = web.list("corpus") + web.list("edges")
        assertTrue(cases.size > 1_700)
        val wrong = cases.filter { WebMarkdown.htmlToMarkdown(it.text("html")) != it.text("markdown") }
        val first = wrong.firstOrNull()
        assertEquals(first?.text("markdown"), first?.let { WebMarkdown.htmlToMarkdown(it.text("html")) }, "${wrong.size} differ: ${wrong.take(9).map { it.text("name") }}")
    }

    @Test
    fun `a whole export is the web's file, name included`() {
        val files = web.list("files")
        assertEquals(listOf("small", "titles", "only-locked"), files.map { it.text("name") })
        for (case in files) {
            val notes = case.list("notes").mapIndexed { index, it ->
                if (it.flag("decryptionFailed")) locked(index)
                else note(index, it.text("title"), it.text("content"), it.getValue("tags").jsonArray.map { tag -> tag.jsonPrimitive.content })
            }
            val file = MarkdownExporter.export(notes, Instant.parse(web.text("exportedAt")), ZoneOffset.UTC).files.singleOrNull()
            // The web saves an empty file for no notes. The phone says there is nothing to export.
            assertEquals(case.text("fileText"), file?.text().orEmpty(), case.text("name"))
            if (file != null) assertEquals(case.text("fileName"), file.name)
        }
    }

    @Test
    fun `a very long list converts`() {
        val items = 20_000
        val html = (1..items).joinToString("", "<ul>", "</ul>") { "<li>item $it</li>" }
        assertEquals((1..items).joinToString("\n") { "- item $it" }, WebMarkdown.htmlToMarkdown(html))
    }

    // Splitting

    @Test
    fun `a library over the limit is split into files that join back into one`() {
        val notes = List(5, ::note)
        val whole = export(notes).files.single()
        assertEquals(1, export(notes, whole.size).files.size)
        val split = export(notes, whole.size - 1)
        assertEquals(listOf("yidhan-export-2026-12-26-093000-part-1-of-2.md", "yidhan-export-2026-12-26-093000-part-2-of-2.md"), split.files.map { it.name })
        assertEquals(whole.text(), split.files.joinToString("\n\n---\n\n") { it.text() })
        assertTrue(ExportCopy.split(ExportFormat.MARKDOWN) in ExportCopy.lines(split, ExportFormat.MARKDOWN))
    }

    @Test
    fun `a note too large for any file is alone in one, and counted`() {
        val export = export(listOf(note(1), note(2, content = "x".repeat(500)), note(3)), 200)
        assertEquals(listOf(false, true, false), export.files.map { it.isOverSizeLimit })
        assertEquals(1, export.oversizedCount)
    }
}
