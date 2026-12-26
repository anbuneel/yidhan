package com.yidhan.core.backup

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.KotlinVectorTest
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.export.LibraryExport
import com.yidhan.core.export.LibraryExporter.Limits
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.noteId
import com.yidhan.core.vault.fixedClock
import com.yidhan.core.vault.json
import com.yidhan.core.vault.labelledRandom
import java.io.File
import java.time.Instant
import java.time.ZoneOffset
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject

/**
 * Reads `swift-backup-files.json`, the iPhone's backups that the web restores, and makes the same
 * backups here. They are written to `kotlin-backup-files.json`, for the web
 * (`swiftBackupImport.test.ts`) and Swift (`KotlinBackupFilesTests.swift`) to restore.
 *
 *     YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*BackupWriterTest'
 */
class BackupWriterTest {
    private val swift = Fixtures.read(File("../../tests/contract-fixtures/swift-backup-files.json"))
    private val written = File("../../tests/contract-fixtures/kotlin-backup-files.json")
    private val exportedAt = Instant.parse(swift.text("exportedAt"))

    /** Cheap, for what Argon2id has no part in. */
    private val quick = BackupWriter { _, _, _, length -> ByteArray(length) }

    private fun BackupWriter.write(notes: List<LibraryNote>, passphrase: String, limits: Limits = Limits.WEB, check: () -> Unit = {}) = runBlocking {
        PassphraseBytes(passphrase).use { write(notes, it, exportedAt, ZoneOffset.UTC, limits, check) }
    }

    private fun open(file: ByteArray, passphrase: String) = runBlocking { EncryptedBackup(testEngine).open(file, passphrase.toCharArray()) }

    private class Case(val json: JsonObject, val payloads: List<ByteArray>, val notes: List<LibraryNote>) {
        val name = json.text("name")
        val passphrase = json.text("passphrase")
        val limits = Limits(json.int("maxNotes"), Limits.WEB.maxBytes)
    }

    /** The notes of the iPhone's files, and a locked one where it had one. */
    private val cases by lazy {
        swift.list("cases").map { case ->
            val payloads = case.list("files").map { open(it.text("fileText").toByteArray(), case.text("passphrase")) }
            var number = 0
            val notes = payloads.flatMap { payload ->
                val plan = BackupRestorePlan.read(payload, Instant.now())
                val tags = plan.tags.associate { it.key to LibraryTag("id of ${it.key}", it.key, it.color) }
                plan.notes.map { LibraryNote(noteId(++number), LibraryNote.Opened(NoteText(it.title, it.content)), it.pinned, it.updatedAt, it.tagKeys.map(tags::getValue), it.createdAt) }
            }
            Case(case, payloads, notes + List(case.int("lockedCount")) { LibraryNote(noteId(++number), null) })
        }
    }

    private fun make(case: Case): LibraryExport =
        BackupWriter(EncryptedBackup(testEngine, fixedClock(swift.text("exportedAt")), labelledRandom("backup file:${case.name}"))).write(case.notes, case.passphrase, case.limits)

    @Test
    fun `locked notes alone, or no notes, make no file, and a stop makes none either`() {
        assertEquals(0, quick.write(emptyList(), "x").files.size)
        val locked = quick.write(listOf(LibraryNote(noteId(1), null)), "x")
        assertEquals(0 to 1, locked.files.size to locked.lockedCount)
        assertFailsWith<CancellationException> { quick.write(cases.first().notes, "x") { throw CancellationException() } }
    }

    @Test
    fun `the payload has the iPhone's bytes, and each file opens with its passphrase only`() {
        for (case in cases) {
            val export = make(case)
            assertEquals(case.json.list("files").map { it.text("name") to it.int("noteCount") }, export.files.map { it.name to it.noteCount })
            assertEquals(case.json.int("lockedCount"), export.lockedCount)
            for ((file, payload) in export.files zip case.payloads) assertEquals(payload.decodeToString(), open(file.bytes(), case.passphrase).decodeToString())
            assertFailsWith<BackupException> { open(export.files.first().bytes(), "another passphrase") }
        }
    }

    @Test
    fun `the committed file is what this code writes`() {
        val about = listOf(
            "Written by the Kotlin tests. Do not edit: in android/, run YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*BackupWriterTest'",
            "Every note, tag and passphrase in this file is fake.",
        )
        val fresh = KotlinVectorTest.serialize(
            json(
                "about" to about,
                "exportedAt" to swift.text("exportedAt"),
                "cases" to cases.map { case ->
                    val files = make(case).files.map { json("name" to it.name, "noteCount" to it.noteCount, "fileText" to it.bytes().decodeToString()) }
                    JsonObject(case.json + json("files" to files))
                },
            ),
        )
        if (System.getenv("YIDHAN_WRITE_KOTLIN_VECTORS") == "1") return written.writeText(fresh)
        assertTrue(written.exists() && written.readText() == fresh, "kotlin-backup-files.json is stale. ${about.first()}")
    }

    @Test
    fun `a sealed file never passes the limit, and one note too large for any has its own`() {
        val notes = List(40) { LibraryNote(noteId(it), LibraryNote.Opened(NoteText("Note $it", "<p>${"x".repeat(it * 37)}</p>")), editedAt = exportedAt, createdAt = exportedAt) }
        for (limit in 3_000..3_004) {
            val export = quick.write(notes, "x", Limits(1_000, limit))
            assertTrue(export.files.size > 5)
            assertEquals(40, export.files.sumOf { it.noteCount })
            for (file in export.files) assertTrue(file.size <= limit, "${file.size}")
        }
        // The bound is exact: a payload of that length fills the file to within one base64 group.
        val largest = EncryptedBackup.maxPayloadBytes(3_000)
        val file = runBlocking { EncryptedBackup { _, _, _, length -> ByteArray(length) }.create(ByteArray(largest), "x".toCharArray()) }
        assertTrue(file.size in 2_997..3_000, "${file.size}")
        assertEquals(1, quick.write(listOf(notes.last()), "x", Limits(1_000, 1_500)).oversizedCount)
        assertEquals(listOf(1_000, 1), quick.write(List(1_001) { notes[0] }, "x").files.map { it.noteCount })
    }
}
