package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import com.yidhan.app.library.FadedNotes
import com.yidhan.app.library.FadedNotesScreen
import com.yidhan.app.library.LibraryActions
import com.yidhan.app.library.LibraryScreen
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.library.FadedNote
import com.yidhan.core.library.LibraryBuilder
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.search.SearchMatch
import com.yidhan.core.search.SearchOutcome
import com.yidhan.core.search.SearchState
import com.yidhan.core.settings.LibraryViewChoice
import java.time.Duration
import java.time.Instant
import java.util.UUID

// The library in each state, with no server behind it. Every note is made up.

private val now = Instant.parse("2026-12-26T09:30:00Z")

private fun note(number: Long, title: String, content: String, age: Duration, pinned: Boolean = false, vararg tags: String) = LibraryNote(
    LowercaseUuid(UUID(0, number)),
    LibraryNote.Opened(NoteText(title, content)),
    pinned,
    now - age,
    tags.map { LibraryTag(it, it) },
)

private val garden = note(
    1, "Garden in winter",
    "<p>Move the pots in <strong>before</strong> the first frost.</p><ul><li><p>Lemon tree</p></li><li><p>Both rosemary pots</p></li></ul>" +
        "<h2>Later</h2><p>Cut back the vine. Leave the seed heads for the birds until spring, and mulch the beds with the leaves from the big tree.</p>",
    Duration.ofMinutes(12), pinned = true, tags = arrayOf("garden", "home", "winter"),
)

private val notes = listOf(
    garden,
    note(2, "", "<p>Ask Amma about the lime pickle recipe, and how long it sits in the sun</p>", Duration.ofHours(3)),
    note(3, "திருக்குறள்", "<p>அகர முதல எழுத்தெல்லாம் ஆதி<br>பகவன் முதற்றே உலகு.</p>", Duration.ofDays(1), tags = arrayOf("reading")),
    LibraryNote(LowercaseUuid(UUID(0, 4)), opened = null, editedAt = now - Duration.ofDays(2)),
    note(5, "Packing", "<ol><li><p>Passport</p></li><li><p>Charger</p></li></ol>", Duration.ofDays(9), tags = arrayOf("travel")),
    note(6, "", "", Duration.ofDays(120)),
)

/** Enough notes, back to 2024, for the months and years to start folded. */
private val manyNotes = notes + (0..23).map { index ->
    val titles = listOf("A letter to Mira", "Packing for Kodaikanal", "The second draft", "Notes on the harvest", "Call with the press", "The house, in lists")
    note(100L + index, titles[index % titles.size], "<p>A made-up note, for the picture.</p>", Duration.ofDays(10L + index * index + index * 8))
}

private val results = SearchState(
    "pots the",
    SearchOutcome.Ranked(
        notes.take(2),
        mapOf(
            garden.id to SearchMatch(setOf("pots", "the"), "Garden in winter", "Move the pots in before the first frost.\nLemon tree\nBoth rosemary pots\nLater\nCut back the vine."),
            notes[1].id to SearchMatch(setOf("the"), "", "Ask Amma about the lime pickle recipe, and how long it sits in the sun"),
        ),
    ),
)

val librarySamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "notes" to LibraryState.Loaded(notes),
    "list" to LibraryState.Loaded(notes),
    "months" to LibraryState.Loaded(manyNotes.drop(4)),
    "list, months" to LibraryState.Loaded(manyNotes.drop(4)),
    "refreshing" to LibraryState.Loaded(notes, isRefreshing = true),
    "refresh failed" to LibraryState.Loaded(notes.drop(3), refreshFailure = LibraryFailure.OFFLINE),
    "reader" to LibraryState.Loaded(notes, open = garden),
    "loading" to LibraryState.Loading,
    "empty" to LibraryState.Loaded(emptyList()),
    "offline" to LibraryState.Failed(LibraryFailure.OFFLINE),
    "server error" to LibraryState.Failed(LibraryFailure.SERVER),
    "unsafe data" to LibraryState.Failed(LibraryFailure.UNSAFE_DATA),
).map { (name, state) -> sample(name, state) } + listOf(
    "search results" to results,
    "list, search results" to results,
    "search with operators" to SearchState("is:pinned", SearchOutcome.Filtered(listOf(garden))),
    "search running" to SearchState("pots", SearchOutcome.Pending),
    "search, nothing found" to SearchState("a long query that does not fit in the field", SearchOutcome.Ranked(emptyList(), emptyMap())),
).map { (name, search) -> sample(name, LibraryState.Loaded(notes), search) } + listOf(
    "tag filter" to { TagFilterSample() },
    "faded notes" to { FadedNotesSample() },
)

@Composable
private fun TagFilterSample() {
    val tags = LibraryBuilder.byName(notes.flatMap { it.tags })
    var filter by remember { mutableStateOf(garden.tags.take(1)) }
    LibraryScreen(
        LibraryState.Loaded(notes, tags = tags, filter = filter), now, onOpen = {}, onClose = {}, onLoad = {}, onLock = {}, onSignOut = {}, onNew = {},
        onTag = { filter = if (it in filter) filter - it else filter + it }, onAllTags = { filter = emptyList() },
        actions = LibraryActions(onPin = {}, onDelete = {}, onNewTag = {}, onEditTag = {}, onFaded = {}),
    )
}

@Composable
private fun FadedNotesSample() = FadedNotesScreen(
    FadedNotes.Loaded(notes.mapIndexed { days, note -> FadedNote(note, now - Duration.ofDays(days * 6L)) }), now,
    onRestore = {}, onDelete = {}, onDeleteAll = {}, onRefresh = {}, onDone = {},
)

private fun sample(name: String, state: LibraryState, search: SearchState = SearchState()): Pair<String, @Composable () -> Unit> {
    val view = if (name.startsWith("list")) LibraryViewChoice.LIST else LibraryViewChoice.CARDS
    return name to { LibraryScreen(state, now, onOpen = {}, onClose = {}, onLoad = {}, onLock = {}, onSignOut = {}, search, view = view) }
}
