package com.yidhan.core.export

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.flag
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.export.LibraryExporter.Limits
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.noteId
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset
import java.util.Base64
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

fun ExportFile.bytes(): ByteArray = ByteArrayOutputStream().also(::writeTo).toByteArray()

class LibraryExportTest {
    private val time = Instant.parse("2026-12-26T09:30:00.123456Z")

    private fun note(number: Int, title: String = "Note $number", content: String = "<p>Body $number</p>") =
        LibraryNote(noteId(number), LibraryNote.Opened(NoteText(title, content)), editedAt = time, createdAt = time)

    private fun locked(number: Int) = LibraryNote(noteId(number), opened = null, editedAt = time, tags = listOf(LibraryTag("t9", "only on a locked note")))

    private fun export(notes: List<LibraryNote>, limits: Limits = Limits.WEB) = LibraryExporter.export(notes, time, ZoneOffset.UTC, limits)

    private fun ExportFile.titles() = Json.parseToJsonElement(bytes().decodeToString()).jsonObject.list("notes").map { it.text("title") }

    // Where it should not fire

    @Test
    fun `a locked note is left out and counted, with its tags`() {
        val export = export(listOf(note(1), locked(2), note(3), locked(4)))
        assertEquals(listOf("Note 1", "Note 3"), export.files.single().titles())
        assertEquals(2 to 2, export.noteCount to export.lockedCount)
        assertFalse("locked" in export.files.single().bytes().decodeToString())
        assertTrue("2 notes could not be included — they could not be opened on this device." in ExportCopy.lines(export, ExportFormat.JSON))
    }

    @Test
    fun `locked notes alone, or none at all, make no file`() {
        val onlyLocked = export(listOf(locked(1)))
        assertEquals(emptyList(), onlyLocked.files)
        assertEquals(listOf(ExportCopy.NOTHING_TO_EXPORT, "1 note could not be included — it could not be opened on this device."), ExportCopy.lines(onlyLocked, ExportFormat.JSON))
        assertEquals(listOf(ExportCopy.NOTHING_TO_EXPORT), ExportCopy.lines(export(emptyList()), ExportFormat.JSON))
    }

    @Test
    fun `no id, user or key is in the file`() {
        val text = export(listOf(note(1).copy(tags = listOf(LibraryTag("d0000000-0000-4000-8000-000000000001", "home"))))).files.single().bytes().decodeToString()
        assertFalse(noteId(1).value in text)
        assertFalse("d0000000" in text)
    }

    @Test
    fun `a cancelled export stops before the next note`() {
        var checks = 0
        assertFailsWith<InterruptedException> {
            LibraryExporter.export(List(5, ::note), time) { if (++checks == 3) throw InterruptedException() }
        }
        assertEquals(3, checks)
    }

    // The web's format

    /**
     * The files the iPhone wrote are checked against the web's importer, byte for byte
     * (`src/utils/swiftExportImport.test.ts`). The same notes must give the same files here.
     */
    @Test
    fun `the same notes give the iPhone's files, which the web imports`() {
        val fixture = Fixtures.read(File("../../tests/contract-fixtures/swift-export-files.json"))
        val limits = fixture.obj("limits")
        assertEquals(Limits.WEB, Limits(limits.int("maxNotes"), limits.int("maxBytes")))
        val cases = fixture.list("cases")
        assertTrue(cases.size >= 6)
        for (case in cases) {
            val files = case.list("files")
            val read = files.map { Json.parseToJsonElement(inflate(it.text("deflateBase64"))).jsonObject }
            val colors = read.flatMap { it.list("tags") }.associate { it.text("name") to it.text("color") }
            val notes = read.flatMap { it.list("notes") }.mapIndexed { index, note ->
                LibraryNote(
                    noteId(index + 1),
                    LibraryNote.Opened(NoteText(note.text("title"), note.text("content"))),
                    note.flag("pinned"),
                    Instant.parse(note.text("updatedAt")),
                    note.getValue("tags").jsonArray.map { it.jsonPrimitive.content }.map { LibraryTag("id of $it", it, colors[it]) },
                    Instant.parse(note.text("createdAt")),
                )
            } + List(case.int("lockedCount")) { locked(90_000 + it) }
            val export = LibraryExporter.export(notes, Instant.parse(fixture.text("exportedAt")), ZoneOffset.UTC)
            val name = case.text("name")
            assertEquals(case.int("noteCount") to case.int("lockedCount"), export.noteCount to export.lockedCount, name)
            assertEquals(files.map { it.text("name") }, export.files.map { it.name }, name)
            assertEquals(files.map { it.int("noteCount") }, export.files.map { it.noteCount }, name)
            assertEquals(files.map { it.int("byteCount") }, export.files.map { it.size }, name)
            assertEquals(files.map { it.text("sha256") }, export.files.map { MessageDigest.getInstance("SHA-256").digest(it.bytes()).hex() }, name)
        }
    }

    private fun inflate(base64: String) =
        InflaterInputStream(ByteArrayInputStream(Base64.getDecoder().decode(base64)), Inflater(true)).readBytes().decodeToString()

    @Test
    fun `half an emoji is escaped as JavaScript does, and a tag with no colour is stone`() {
        val odd = note(1, title = "a\uD83D b\uDC4D \uD83D\uDC4D").copy(tags = listOf(LibraryTag("t", "x")))
        val text = export(listOf(odd)).files.single().bytes().decodeToString()
        assertTrue("\"title\": \"a\\ud83d b\\udc4d \uD83D\uDC4D\"" in text, text)
        assertTrue("\"color\": \"stone\"" in text)
    }

    @Test
    fun `dates are cut to the millisecond, and a missing one takes the other`() {
        fun dates(note: LibraryNote) = Json.parseToJsonElement(export(listOf(note)).files.single().bytes().decodeToString()).jsonObject
            .list("notes").single().let { it.text("createdAt") to it.text("updatedAt") }
        val stamp = "2026-12-26T09:30:00.123Z"
        assertEquals(stamp to stamp, dates(note(1).copy(createdAt = null)))
        assertEquals(stamp to stamp, dates(note(1).copy(createdAt = null, editedAt = null)))
        assertEquals("2026-01-01T00:00:00.000Z" to stamp, dates(note(1).copy(createdAt = Instant.parse("2026-01-01T00:00:00Z"))))
    }

    // Splitting

    @Test
    fun `a library over a limit is split, in order, and says so`() {
        val export = export(List(7, ::note), Limits(3, 1_000_000))
        assertEquals(listOf(3, 3, 1), export.files.map { it.noteCount })
        assertEquals(List(7) { "Note $it" }, export.files.flatMap { it.titles() })
        assertEquals("yidhan-backup-2026-12-26-093000-part-2-of-3.json", export.files[1].name)
        assertEquals(listOf("7 notes, in 3 files.", ExportCopy.split(ExportFormat.JSON), ExportCopy.NOT_ENCRYPTED), ExportCopy.lines(export, ExportFormat.JSON))
    }

    @Test
    fun `a file may be exactly the limit, and one byte less splits it`() {
        val notes = listOf(note(1), note(2))
        val whole = export(notes).files.single().size
        assertEquals(1, export(notes, Limits(10, whole)).files.size)
        assertEquals(2, export(notes, Limits(10, whole - 1)).files.size)
    }

    @Test
    fun `a note too large for any file is alone in one, and counted`() {
        val export = export(listOf(note(1), note(2, content = "x".repeat(5_000)), note(3)), Limits(10, 2_000))
        assertEquals(listOf(false, true, false), export.files.map { it.isOverSizeLimit })
        assertEquals(1, export.oversizedCount)
        assertTrue("1 note is larger than 10 MB. The web cannot import the file that holds it." in ExportCopy.lines(export, ExportFormat.JSON))
    }
}
