package com.yidhan.core.search

import com.yidhan.core.crypto.NoteText
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.noteId
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import kotlin.test.assertNotNull
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking

// Every note, title and id here is made up.

internal val newYork: ZoneId = ZoneId.of("America/New_York")

/** A time in [newYork], as `2026-03-14T23:59`. */
internal fun newYorkTime(text: String): Instant = LocalDateTime.parse(text).atZone(newYork).toInstant()

internal fun note(
    number: Int,
    title: String = "",
    content: String = "",
    pinned: Boolean = false,
    editedAt: Instant? = Instant.parse("2026-05-28T12:00:00Z"),
    tags: List<String> = emptyList(),
    isLocked: Boolean = false,
) = LibraryNote(
    noteId(number),
    if (isLocked) null else LibraryNote.Opened(NoteText(title, content)),
    pinned,
    editedAt,
    tags.map { LibraryTag("tag-$it", it) },
)

/** The answer to one query, as the library gets it. */
internal fun ask(notes: List<LibraryNote>, query: String, zone: ZoneId = newYork): SearchOutcome {
    val search: LibrarySearch
    runBlocking {
        search = LibrarySearch(this, Dispatchers.Default, { zone })
        search.show(notes)
        search.setQuery(query)
    }
    return search.state.value.outcome
}

internal val SearchOutcome.notes: List<LibraryNote>?
    get() = when (this) {
        SearchOutcome.All, SearchOutcome.Pending -> null
        is SearchOutcome.Filtered -> notes
        is SearchOutcome.Ranked -> notes
    }

/** The numbers of the notes a query finds, in order. */
internal fun found(notes: List<LibraryNote>, query: String, zone: ZoneId = newYork): List<Int> =
    assertNotNull(ask(notes, query, zone).notes, query).map { it.id.value.takeLast(12).toInt() }
