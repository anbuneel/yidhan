package com.yidhan.core.export

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.flag
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.textOrNull
import com.yidhan.core.crypto.uuid
import com.yidhan.core.export.LibraryExporter.Limits
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import java.io.File
import java.time.Instant
import java.time.ZoneOffset
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** `swift-markdown-account-exports.json`: files the iPhone wrote, which the web's own code checks (`swiftAccountExport.test.ts`). */
class AccountExportTest {
    private val fixture = Fixtures.read(File("../../tests/contract-fixtures/swift-markdown-account-exports.json"))
    private val exportedAt = Instant.parse(fixture.text("exportedAt"))

    private fun JsonObject.notes(tags: Map<String, LibraryTag> = emptyMap()) = list("notes").map { note ->
        LibraryNote(
            uuid(note.text("id")),
            if (note.flag("decryptionFailed")) null else LibraryNote.Opened(NoteText(note.text("title"), note.text("content"))),
            note.flag("pinned"),
            Instant.parse(note.text("updatedAt")),
            note.getValue("tags").jsonArray.map { it.jsonPrimitive.content }.map { tags[it] ?: LibraryTag("id of $it", it) },
            Instant.parse(note.text("createdAt")),
        )
    }

    private fun assertFiles(case: JsonObject, export: LibraryExport) {
        val name = case.text("name")
        assertEquals(case.list("files").map { it.text("name") to it.int("noteCount") }, export.files.map { it.name to it.noteCount }, name)
        for ((expected, file) in case.list("files") zip export.files) assertEquals(expected.text("text"), file.bytes().decodeToString(), name)
    }

    private class Case(val json: JsonObject, val notes: List<LibraryNote>, val details: AccountExportDetails)

    private fun case(name: String): Case {
        val json = fixture.list("account").first { it.text("name") == name }
        val tags = json.list("tags").map { LibraryTag("id of ${it.text("name")}", it.text("name"), it.text("color")) }
        return Case(
            json,
            json.notes(tags.associateBy { it.name }),
            AccountExportDetails(
                json.obj("profile").textOrNull("displayName"),
                json.obj("profile").text("email"),
                // In another order, and without one the phone has and the server does not.
                tags.filter { it.name != "made on the phone" }.reversed(),
                json.list("shareLinks").map { AccountLetter(it.text("noteId"), it.text("token"), it.textOrNull("expiresAt"), it.text("createdAt")) },
            ),
        )
    }

    private fun Case.export(limits: Limits = Limits.WEB) = AccountExporter.export(notes, details, exportedAt, ZoneOffset.UTC, limits)

    @Test
    fun `the same accounts give the iPhone's files, which the web imports`() {
        assertEquals(listOf("full", "bare", "empty", "only-locked"), fixture.list("account").map { it.text("name") })
        for (name in listOf("full", "bare", "empty", "only-locked")) case(name).run { assertFiles(json, export()) }
    }

    @Test
    fun `the same notes give the iPhone's Markdown files, which the web imports`() {
        for (case in fixture.list("markdown")) {
            assertFiles(case, MarkdownExporter.export(case.notes(), exportedAt, ZoneOffset.UTC, case.int("maxBytes")))
        }
    }

    // Where it should not fire

    @Test
    fun `a locked note gives only its count, and its letter no title`() {
        val export = case("full").export()
        val text = export.files.single().bytes().decodeToString()
        assertEquals(3 to 1, export.noteCount to export.lockedCount)
        assertEquals(listOf("Pinned \"plan\" / caf\u00E9", "Untitled", "Untitled", "Untitled"),
            Json.parseToJsonElement(text).jsonObject.list("shareLinks").map { it.text("noteTitle") })
        assertFalse("id of" in text, "a tag's id")
        assertEquals(
            listOf("3 notes, in 1 file.", "It lists 4 letters.", "1 note could not be included — it could not be opened on this device.", ExportCopy.NOT_ENCRYPTED),
            ExportCopy.lines(export, ExportFormat.FULL_BACKUP),
        )
    }

    @Test
    fun `an account with no notes gets a file that says so`() {
        val export = case("only-locked").export()
        assertEquals(1, export.files.size)
        assertTrue(ExportCopy.lines(export, ExportFormat.FULL_BACKUP).first().startsWith("No notes, in 1 file."))
    }

    @Test
    fun `each part of a split backup has the email, the tags and the letters`() {
        val export = case("full").export(Limits(1, 100_000))
        assertEquals(3, export.files.size)
        val parts = export.files.map { Json.parseToJsonElement(it.bytes().decodeToString()).jsonObject }
        for (field in listOf("profile", "tags", "shareLinks")) assertEquals(1, parts.map { it.getValue(field) }.toSet().size, field)
        assertEquals(listOf(1, 1, 1), parts.map { it.list("notes").size })
    }
}
