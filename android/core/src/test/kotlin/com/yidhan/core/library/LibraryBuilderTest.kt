package com.yidhan.core.library

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.uuid
import com.yidhan.core.session.migrated
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

class LibraryBuilderTest {
    private val rows = LibraryRows(migrated)

    private fun build(notes: List<ServerNoteRow>, tags: List<ServerTagRow> = emptyList(), links: List<ServerNoteTagRow> = emptyList()) =
        LibraryBuilder.build(PulledRows(notes, tags, links), migrated.master(), migrated.userId)

    /** `swift-server-rows.json`: rows the iPhone's sync wrote, as PostgREST returns them. */
    @Test
    fun `every server row in the shared vectors opens with its text and dates`() {
        val file = Fixtures.read(File("../../tests/contract-fixtures/swift-server-rows.json"))
        val stored = file.list("notes")
        assertEquals(3, stored.size)
        val library = LibraryBuilder.build(
            PulledRows(stored.map(ServerNoteRow::read)), masterKey(file.text("masterKeyHex")), uuid(file.text("userId")),
        ).associateBy { it.id.value }
        for (row in stored) {
            val note = library.getValue(row.text("id"))
            val expected = row.obj("expect")
            assertEquals(expected.text("title"), note.opened?.text?.title)
            assertEquals(expected.text("content"), note.opened?.text?.content)
            assertEquals(assertNotNull(LibraryTime.parse(row.text("display_updated_at"))), note.editedAt)
        }
    }

    @Test
    fun `a key wiped before or during the read gives no library, and no locked notes`() {
        val notes = rows.two().notes
        assertFailsWith<KeyWipedException> {
            LibraryBuilder.build(PulledRows(notes), migrated.master().apply { wipe() }, migrated.userId)
        }
        val keys = migrated.master()
        // The first walk checks for plaintext. The lock comes with the second, which decrypts.
        var walks = 0
        val locking = object : List<ServerNoteRow> by notes {
            override fun iterator(): Iterator<ServerNoteRow> {
                if (++walks == 2) keys.wipe()
                return notes.iterator()
            }
        }
        assertFailsWith<KeyWipedException> { LibraryBuilder.build(PulledRows(locking), keys, migrated.userId) }
        assertEquals(2, walks)
    }

    @Test
    fun `a column of the wrong type or a bad id fails the read, and an unknown column does not`() {
        val good = rows.note(1, "Good").toJson()
        fun with(column: String, value: JsonElement) = JsonObject(good + (column to value))
        assertEquals(rows.note(1, "Good").id, ServerNoteRow.read(with("added_later", JsonArray(emptyList()))).id)
        for ((column, value) in listOf(
            "id" to JsonPrimitive("not-a-uuid"), "id" to JsonNull, "title" to JsonPrimitive(1), "content" to JsonArray(emptyList()),
            "encryption_version" to JsonPrimitive("1"), "encryption_version" to JsonPrimitive(1.5), "pinned" to JsonPrimitive("true"),
        )) assertFailsWith<MalformedRowException>("$column $value") { ServerNoteRow.read(with(column, value)) }
    }

    @Test
    fun `notes come newest edit first, pinned in their own chapter, with their tags by name`() {
        val notes = build(
            listOf(
                rows.note(1, "Older", updatedAt = "2026-12-01T10:00:00+00:00"),
                rows.note(2, "Newer", updatedAt = "2026-12-12T10:00:00.5+00:00"),
                rows.note(3, "Pinned", pinned = true, updatedAt = "2026-11-01T10:00:00+00:00"),
            ),
            listOf(ServerTagRow("t1", "Work"), ServerTagRow("t2", "journal"), ServerTagRow("t3", "Unlinked")),
            listOf(
                ServerNoteTagRow(noteId(2).value, "t1"),
                ServerNoteTagRow(noteId(2).value.uppercase(), "t2"),
                ServerNoteTagRow(noteId(2).value, "missing"),
            ),
        )
        assertEquals(listOf<String?>("Newer", "Older", "Pinned"), notes.map { it.opened?.text?.title })
        assertEquals(listOf(listOf("journal", "Work"), emptyList(), emptyList()), notes.map { note -> note.tags.map { it.name } })
        val chapters = LibraryChapter.group(notes, Instant.parse("2026-12-13T12:00:00Z"), ZoneOffset.UTC)
        assertEquals(
            listOf(LibraryChapter.PINNED to listOf(noteId(3)), LibraryChapter.THIS_WEEK to listOf(noteId(2)), LibraryChapter("2026-12", "December") to listOf(noteId(1))),
            chapters.map { (chapter, inside) -> chapter to inside.map { it.id } },
        )
    }

    @Test
    fun `the display date wins over the server's`() {
        val row = rows.note(1, "A").copy(displayUpdatedAt = "2026-01-02T03:04:05+00:00")
        assertEquals(Instant.parse("2026-01-02T03:04:05Z"), build(listOf(row)).single().editedAt)
        assertEquals(Instant.parse("2026-12-01T09:00:00Z"), build(listOf(row.copy(displayUpdatedAt = null, updatedAt = null))).single().editedAt)
    }

    @Test
    fun `chapter boundaries match the web`() {
        val now = Instant.parse("2026-12-13T18:00:00Z")
        for ((day, key) in listOf(
            "2026-12-14" to "thisWeek", "2026-12-13" to "thisWeek", "2026-12-06" to "thisWeek", "2026-12-05" to "2026-12",
            "2026-12-01" to "2026-12", "2026-11-30" to "2026-11", "2026-01-01" to "2026-01", "2025-12-31" to "2025",
            "2025-01-01" to "2025", "2019-06-10" to "2019",
        )) assertEquals(key, LibraryChapter.of(Instant.parse("${day}T23:59:00Z"), now, ZoneOffset.UTC).key, day)
        // The reader's day, not UTC's: this is 30 November in New York, and 1 December in UTC.
        assertEquals("November", LibraryChapter.of(Instant.parse("2026-12-01T04:00:00Z"), Instant.parse("2026-12-14T12:00:00Z"), ZoneId.of("America/New_York")).label)
        // In the first week of January, late December is This week, and before that last year.
        val newYear = Instant.parse("2027-01-03T12:00:00Z")
        assertEquals(LibraryChapter.THIS_WEEK, LibraryChapter.of(Instant.parse("2026-12-27T12:00:00Z"), newYear, ZoneOffset.UTC))
        assertEquals("2026", LibraryChapter.of(Instant.parse("2026-12-26T12:00:00Z"), newYear, ZoneOffset.UTC).label)
    }

    @Test
    fun `months come before past years, newest first`() {
        val dates = listOf("2025-05-01", "2026-03-01", "2019-01-01", "2026-11-01", "2026-12-12")
        val notes = build(dates.mapIndexed { index, day -> rows.note(index + 1, "Note", updatedAt = "${day}T10:00:00+00:00") })
        val chapters = LibraryChapter.group(notes, Instant.parse("2026-12-13T12:00:00Z"), ZoneOffset.UTC)
        assertEquals(listOf("This week", "November", "March", "2025", "2019"), chapters.keys.map { it.label })
    }

    @Test
    fun `months and years start folded in a larger library`() {
        val march = LibraryChapter("2026-03", "March")
        for (chapter in listOf(LibraryChapter.PINNED, LibraryChapter.THIS_WEEK)) assertTrue(LibraryChapter.startsOpen(chapter, LibraryChapter.PINNED, 500))
        assertTrue(LibraryChapter.startsOpen(march, LibraryChapter.PINNED, 19))
        assertFalse(LibraryChapter.startsOpen(march, LibraryChapter.PINNED, 20))
        assertTrue(LibraryChapter.startsOpen(march, march, 20))
        assertFalse(LibraryChapter.startsOpen(LibraryChapter("2025", "2025"), march, 20))
    }

    @Test
    fun `relative times match the web`() {
        val now = Instant.ofEpochSecond(1_800_000_000)
        val day = 86_400L
        for ((secondsAgo, text) in listOf(
            -500L to "Just now", 59L to "Just now", 60L to "1 minute ago", 125L to "2 minutes ago", 3600L to "1 hour ago", 7200L to "2 hours ago",
            day to "Yesterday", 3 * day to "3 days ago", 7 * day to "1 week ago", 21 * day to "3 weeks ago", 28 * day to "4 weeks ago",
            29 * day to "4 weeks ago", 30 * day to "1 month ago", 200 * day to "6 months ago", 400 * day to "12/11/25",
        )) assertEquals(text, LibraryTime.relative(now.minusSeconds(secondsAgo), now, ZoneOffset.UTC, Locale.US))
    }

    @Test
    fun `timestamps parse with and without fractions, and other text does not`() {
        for (text in listOf("2026-12-13T10:20:30.123456+00:00", "2026-12-13T10:20:30+05:30", "2026-12-13T10:20:30Z")) assertNotNull(LibraryTime.parse(text), text)
        for (text in listOf(null, "", "yesterday")) assertNull(LibraryTime.parse(text))
    }

    @Test
    fun `a card names two tags and counts the rest`() {
        val tags = listOf("a", "b", "c", "d").map { LibraryTag(it, it) }
        assertEquals(listOf("", "a", "a · b", "a · b +2"), listOf(0, 1, 2, 4).map { LibraryCopy.tagLine(tags.take(it)) })
        assertTrue(LibraryFailure.entries.all { LibraryCopy.failureBody(it).isNotEmpty() })
    }
}
