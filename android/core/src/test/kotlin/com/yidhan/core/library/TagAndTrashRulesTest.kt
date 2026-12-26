package com.yidhan.core.library

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.PlaintextNoteException
import com.yidhan.core.session.migrated
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertSame

/** `TagAndTrashRuleTests.swift`. Every name here is made up. */
class TagAndTrashRulesTest {
    private fun tag(name: String) = LibraryTag("tag-$name", name)
    private fun note(number: Int, vararg tags: String) = LibraryNote(noteId(number), LibraryNote.Opened(NoteText("Fake", "")), tags = tags.map(::tag))

    // Names

    @Test
    fun `a name is refused when it is empty, over 20 code units, or taken in any letter case`() {
        val others = listOf("Journal", "Ünïcode")
        fun problem(name: String) = TagRules.problem(TagRules.trimmed(name), others)
        for (name in listOf("", " ", "\u3000\t", "\uFEFF")) assertEquals(TagNameProblem.EMPTY, problem(name))
        for (name in listOf("a".repeat(21), "🌿".repeat(11))) assertEquals(TagNameProblem.TOO_LONG, problem(name))
        for (name in listOf("journal", "  JOURNAL ", "üNÏCODE")) assertEquals(TagNameProblem.TAKEN, problem(name))
        for (name in listOf("  " + "a".repeat(20), "🌿".repeat(10), "U\u0308ni\u0308code")) assertNull(problem(name), name)
        assertEquals("Tag name must be ${TagRules.MAX_NAME_LENGTH} characters or less", TagCopy.problem(TagNameProblem.TOO_LONG))
    }

    // The filter

    @Test
    fun `the filter needs every chosen tag`() {
        val notes = listOf(note(1, "Journal", "Work"), note(2, "Journal"), note(3))
        fun left(vararg chosen: String) = TagFilter.apply(notes, chosen.map(::tag)).map { it.id }
        assertSame(notes, TagFilter.apply(notes, emptyList()))
        assertEquals(listOf(noteId(1), noteId(2)), left("Journal"))
        assertEquals(listOf(noteId(1)), left("Work", "Journal"))
        assertEquals(emptyList(), left("Gone"))
    }

    @Test
    fun `an empty search names the tags as the web does`() {
        fun scope(vararg names: String) = TagFilter.scope(names.map(::tag))
        assertEquals(listOf("Journal", "Journal and Work", "Journal, Work and Home"), listOf(scope("Journal"), scope("Journal", "Work"), scope("Journal", "Work", "Home")))
        assertEquals("Nothing in Journal matches “sundial”.", TagCopy.nothingIn(listOf(tag("Journal")), " sundial "))
    }

    // The trash

    @Test
    fun `the countdown is in the reader's days and never below zero`() {
        val zone = ZoneId.of("America/New_York")
        fun time(text: String) = LocalDateTime.parse(text).atZone(zone).toInstant()
        val deletedAt = time("2026-06-01T23:30")
        for ((now, days) in listOf("2026-06-01T23:45" to 30L, "2026-06-30T01:00" to 1L, "2026-07-01T09:00" to 0L, "2026-08-01T00:00" to 0L)) {
            assertEquals(days, FadedNoteRetention.daysRemaining(deletedAt, time(now), zone), now)
        }
        assertEquals(listOf("Deleted today", "Deleted tomorrow", "Deleted in 12 days"), listOf(0L, 1L, 12L).map(NoteActionCopy::countdown))
        assertEquals(listOf("1 note will", "3 notes will"), listOf(1, 3).map { NoteActionCopy.deleteAllBody(it).substringBefore(" be") })
    }

    @Test
    fun `the trash fails closed as the library does, and a note that does not open is there without words`() {
        val rows = LibraryRows(migrated)
        val at = "2026-12-20T00:00:00+00:00"
        fun faded(vararg notes: ServerNoteRow) = LibraryBuilder.faded(PulledRows(notes.toList()), migrated.master(), migrated.userId)
        assertFailsWith<PlaintextNoteException> { faded(rows.note(1, "One", deletedAt = at), rows.plaintext(2, deletedAt = at)) }
        assertFailsWith<KeyWipedException> {
            LibraryBuilder.faded(PulledRows(listOf(rows.note(1, "One", deletedAt = at))), migrated.master().apply { wipe() }, migrated.userId)
        }
        val shown = faded(rows.note(1, "In the library"), rows.note(2, "Two", deletedAt = at), rows.corrupted(3).copy(deletedAt = "2026-12-21T00:00:00+00:00"))
        assertEquals(listOf(null, "Two"), shown.map { it.note.opened?.text?.title })
        assertEquals(Instant.parse("2026-12-20T00:00:00Z"), shown[1].deletedAt)
    }
}
