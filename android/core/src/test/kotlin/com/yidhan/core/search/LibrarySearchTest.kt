package com.yidhan.core.search

import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.noteId
import com.yidhan.core.session.Gate
import com.yidhan.core.session.SessionHarness
import com.yidhan.core.session.migrated
import com.yidhan.core.session.sessionTest
import com.yidhan.core.session.waysOut
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext

/** The index and the query over time. Where it should not fire comes first. */
class LibrarySearchTest {
    private val rows = LibraryRows(migrated)
    private val LibrarySearch.shown get() = state.value.outcome.notes?.map { it.id }

    /** Waits for every build and search. */
    private suspend fun settle() {
        while (true) currentCoroutineContext().job.children.toList().ifEmpty { return }.joinAll()
    }

    private suspend fun SessionHarness.library(vararg pulls: PulledRows): Library {
        val answers = ArrayDeque(pulls.toList())
        val library = Library(session, { if (answers.size > 1) answers.removeFirst() else answers.first() }, CoroutineScope(currentCoroutineContext()))
        unlocked(migrated)
        library.load().join()
        settled()
        return library
    }

    /** A search whose builds from the [gated]th on wait at [gate], and then finish even when cancelled. */
    private fun gatedTest(gated: Int = 1, body: suspend (LibrarySearch, Gate) -> Unit) = runBlocking {
        val gate = Gate()
        var builds = 0
        val build: suspend (List<LibraryNote>) -> NoteSearchIndex = { notes ->
            withContext(NonCancellable) {
                if (++builds >= gated) gate.pass()
                NoteSearchIndex.build(notes)
            }
        }
        body(LibrarySearch(this, Dispatchers.Default, { newYork }, build), gate)
    }

    // Leaving the unlocked state

    @Test
    fun `every way out drops the index, the query and the results in the same call`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val search = library(rows.two()).search
            search.setQuery("first")
            settled()
            assertEquals(listOf(noteId(1)), search.shown)
            assertEquals(2, search.index?.documents?.size)
            leave()
            assertNull(search.index, name)
            assertEquals(SearchState(), search.state.value, name)
            // A key pressed as it locks.
            search.setQuery("first")
            settled()
            assertNull(search.index, name)
            assertEquals(SearchState(), search.state.value, name)
        }
    }

    @Test
    fun `an unlock after a lock starts with no query`() = sessionTest {
        val library = library(rows.two())
        library.search.setQuery("first")
        session.lock()
        session.unlock(migrated.passphrase.toCharArray()).join()
        library.load().join()
        settled()
        assertEquals(SearchState(), library.search.state.value)
        assertEquals(2, library.search.index?.documents?.size)
    }

    @Test
    fun `an index or an answer that is ready only after a lock is dropped`() = gatedTest { search, gate ->
        search.show(listOf(note(1, "Private fake title")))
        search.setQuery("private")
        gate.untilArrived()
        assertEquals(SearchOutcome.Pending, search.state.value.outcome)
        search.clear()
        gate.open()
        settle()
        assertNull(search.index)
        assertEquals(SearchState(), search.state.value)

        search.show(listOf(note(1, "Private fake title")))
        settle()
        search.setQuery("private")
        search.clear()
        settle()
        assertEquals(SearchState(), search.state.value)
    }

    @Test
    fun `an unsafe read drops the index and the query`() = sessionTest {
        val library = library(rows.two(), PulledRows(rows.two().notes + rows.plaintext(3)))
        library.search.setQuery("fake")
        settled()
        assertEquals(2, library.search.shown?.size)
        library.load().join()
        settled()
        assertEquals(LibraryState.Failed(LibraryFailure.UNSAFE_DATA), library.state.value)
        assertNull(library.search.index)
        assertEquals(SearchState(), library.search.state.value)
    }

    @Test
    fun `a locked note and one in the trash are never in the index`() = sessionTest {
        val faded = rows.note(3, "Fake faded", pinned = true, deletedAt = "2026-12-12T09:00:00+00:00")
        val search = library(PulledRows(rows.two().notes + rows.corrupted(4) + faded)).search
        assertEquals(setOf(noteId(1), noteId(2)), search.index?.documents?.map { it.id }?.toSet())
        for (query in listOf("faded", "\"fake faded\"", "corrupted", "is:pinned")) {
            search.setQuery(query)
            settled()
            assertEquals(emptyList(), search.shown, query)
        }
    }

    // No query

    @Test
    fun `a query of spaces is no query, and one that reads as nothing hides nothing`() {
        val notes = listOf(note(1, "Fake"), note(2, isLocked = true))
        for (query in listOf("", "   ", "\t\n", "\u00A0", "\u3000", "\uFEFF")) assertEquals(SearchOutcome.All, ask(notes, query))
        for (query in listOf("tag:", "before:notadate", "\"\"")) assertEquals(SearchOutcome.Filtered(notes), ask(notes, query))
        assertEquals(emptyList(), ask(notes, "zzzz").notes)
    }

    // Every change to the library

    @Test
    fun `a refresh drops what is gone or locked at once, and finds what is new when it is indexed`() = gatedTest(gated = 2) { search, gate ->
        search.show((1..4).map { note(it, "Harvest $it") })
        search.setQuery("harvest")
        settle()
        assertEquals((1..4).map(::noteId), search.shown)

        // 1 is gone, 2 is locked, 3 has other words, 4 is the same and 5 is new.
        val renamed = note(3, "Renamed")
        search.show(listOf(note(2, isLocked = true), renamed, note(4, "Harvest 4"), note(5, "Harvest 5")))
        assertEquals(listOf(noteId(3), noteId(4)), search.shown)
        assertEquals(renamed, search.state.value.outcome.notes?.first())
        gate.open()
        settle()
        assertEquals(listOf(noteId(4), noteId(5)), search.shown)
        search.setQuery("renamed")
        settle()
        assertEquals(listOf(noteId(3)), search.shown)
    }

    @Test
    fun `another query during a refresh does not show the last one's results`() = gatedTest(gated = 2) { search, gate ->
        val notes = listOf(note(1, "Apple"), note(2, "Pear"))
        search.show(notes)
        search.setQuery("apple")
        settle()
        search.show(notes)
        gate.untilArrived()
        assertEquals(listOf(noteId(1)), search.shown)
        search.setQuery("pear")
        assertEquals(SearchOutcome.Pending, search.state.value.outcome)
        search.setQuery("apple")
        assertEquals(SearchOutcome.Pending, search.state.value.outcome)
        search.setQuery("pear")
        gate.open()
        settle()
        assertEquals(listOf(noteId(2)), search.shown)
        assertEquals("pear", search.state.value.answered)
    }

    @Test
    fun `the index of an older refresh never replaces a newer one`() = gatedTest { search, gate ->
        search.show(listOf(note(1, "Apple")))
        gate.untilArrived()
        search.show(listOf(note(2, "Apple")))
        gate.open()
        settle()
        assertEquals(listOf(noteId(2)), search.index?.documents?.map { it.id })
    }

    @Test
    fun `only the last query is answered`() = runBlocking {
        val search = LibrarySearch(this, Dispatchers.Default)
        search.show(listOf(note(1, "Apple"), note(2, "Pear")))
        settle()
        for (query in listOf("apple", "pe", "pear")) search.setQuery(query)
        settle()
        assertEquals(SearchState("pear", assertIs<SearchOutcome.Ranked>(search.state.value.outcome)), search.state.value)
        assertEquals(listOf(noteId(2)), search.shown)
        // Clearing it does not wait for a search that is running.
        search.setQuery("apple")
        search.setQuery("")
        settle()
        assertEquals(SearchState(), search.state.value)
    }

    @Test
    fun `operators alone do not wait for the index`() = gatedTest { search, gate ->
        val notes = listOf(note(1, "Fake", pinned = true), note(2, "Other"))
        search.show(notes)
        search.setQuery("is:pinned")
        assertNull(search.index)
        assertEquals(SearchOutcome.Filtered(notes.take(1)), search.state.value.outcome)
        gate.open()
        settle()
        assertNotNull(search.index)
    }

    // Memory only

    @Test
    fun `the search code cannot write, log or send`() {
        val files = checkNotNull(File("src/main/kotlin/com/yidhan/core/search").listFiles())
        assertTrue(files.size >= 5)
        val banned = listOf("java.io", "java.nio", "java.net", "println(", "print(", "Logger", "Serializable", "android.")
        for (file in files) for (word in banned) assertTrue(word !in file.readText(), "${file.name} uses $word")
    }

    /** A large library, to see that nothing here is slow by an order. The limit is loose: CI machines vary. */
    @Test
    fun `a thousand long notes are indexed and searched in seconds`() = runBlocking {
        val words = (0 until 8_000).map { "w" + it.toString(36) + "ord" }
        val notes = (1..1_000).map { n -> note(n, "Fake $n", (0 until 400).joinToString(" ", "<p>", "</p>") { words[(n * 31 + it * it) % words.size] }) }
        val started = System.nanoTime()
        val index = NoteSearchIndex.build(notes)
        val built = System.nanoTime()
        NoteSearch.ranked(SearchQuery.parse("w1ord w2orx fake"), notes, index, newYork)
        val searched = System.nanoTime()
        println("Index: ${(built - started) / 1_000_000} ms. Search: ${(searched - built) / 1_000_000} ms.")
        assertTrue(searched - started < 20_000_000_000)
    }
}
