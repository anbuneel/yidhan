package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import com.yidhan.app.library.LibraryScreen
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.LibraryTag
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

val librarySamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "notes" to LibraryState.Loaded(notes),
    "list" to LibraryState.Loaded(notes),
    "refreshing" to LibraryState.Loaded(notes, isRefreshing = true),
    "refresh failed" to LibraryState.Loaded(notes.drop(3), refreshFailure = LibraryFailure.OFFLINE),
    "reader" to LibraryState.Loaded(notes, open = garden),
    "loading" to LibraryState.Loading,
    "empty" to LibraryState.Loaded(emptyList()),
    "offline" to LibraryState.Failed(LibraryFailure.OFFLINE),
    "server error" to LibraryState.Failed(LibraryFailure.SERVER),
    "unsafe data" to LibraryState.Failed(LibraryFailure.UNSAFE_DATA),
).map { (name, state) ->
    val view = if (name == "list") LibraryViewChoice.LIST else LibraryViewChoice.CARDS
    name to { LibraryScreen(state, now, onOpen = {}, onClose = {}, onLoad = {}, onLock = {}, onSignOut = {}, view = view) }
}
