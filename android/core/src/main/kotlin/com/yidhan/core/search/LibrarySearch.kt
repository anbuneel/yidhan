package com.yidhan.core.search

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryNote
import java.time.ZoneId
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What the library shows for a query. */
sealed interface SearchOutcome {
    /** No query: the whole library, in its chapters. */
    data object All : SearchOutcome

    /** Operators only, such as `is:pinned`: the notes that pass, still in their chapters. */
    data class Filtered(val notes: List<LibraryNote>) : SearchOutcome

    /** Free text: one list, best match first. */
    data class Ranked(val notes: List<LibraryNote>, val matches: Map<LowercaseUuid, SearchMatch>) : SearchOutcome

    /** Free text while the index is being built. */
    data object Pending : SearchOutcome
}

data class SearchState(
    /** As typed. */
    val query: String = "",
    val outcome: SearchOutcome = SearchOutcome.All,
    /** The query [outcome] answers. It is behind [query] while a search runs. */
    val answered: String = query,
) {
    /** Never prints what was typed. */
    override fun toString() = "SearchState"
}

/** The words of the search field and its results (`SearchCopy` in `NoteSearch.swift`), from the web. */
object SearchCopy {
    const val PROMPT = "Search notes..."
    const val NO_MATCHES = "No matching notes"
    const val CLEAR = "Clear search"
    const val SEARCHING = "Searching your notes"

    /** What a screen reader says once typing stops. */
    fun announcement(count: Int) = when (count) {
        0 -> "No matching notes."
        1 -> "1 note matches"
        else -> "$count notes match"
    }
}

/**
 * Search over the open library (`LibrarySearch.swift`). [com.yidhan.core.library.Library] owns
 * the only one: it calls [show] with every list of notes it shows, and [clear] in the call that
 * drops them. What is typed, the index and the results are in memory only, and go together.
 *
 * Not thread-safe, like the library: [scope] runs on its thread, and every function is called
 * there. The index is built and searched on [work], so typing waits for neither.
 */
class LibrarySearch internal constructor(
    private val scope: CoroutineScope,
    private val work: CoroutineContext,
    private val zone: () -> ZoneId = ZoneId::systemDefault,
    private val build: suspend (List<LibraryNote>) -> NoteSearchIndex = NoteSearchIndex::build,
) {
    private val mutableState = MutableStateFlow(SearchState())
    val state: StateFlow<SearchState> = mutableState.asStateFlow()

    /** Null when no library is open. */
    private var notes: List<LibraryNote>? = null

    /** Null while it is being built. */
    internal var index: NoteSearchIndex? = null
        private set
    private var indexing: Job? = null
    private var searching: Job? = null

    /** Searches for [query]. Does nothing when no library is open, so a key pressed as it locks leaves nothing behind. */
    fun setQuery(query: String) {
        if (notes == null || query == state.value.query) return
        mutableState.value = state.value.copy(query = query)
        search()
    }

    /** The library shows [notes] now. Results on screen lose what it no longer has at once, before the new index is ready. */
    internal fun show(notes: List<LibraryNote>) {
        stop()
        this.notes = notes
        index = null
        (state.value.outcome as? SearchOutcome.Ranked)?.let { old ->
            val open = notes.filter { it.opened != null }.associateBy { it.id }
            mutableState.value = state.value.copy(outcome = old.copy(notes = old.notes.mapNotNull { open[it.id] }))
        }
        // Cancelled by the next [show] or [clear], and then what it built is dropped.
        indexing = scope.launch {
            index = withContext(work) { build(notes) }
            search()
        }
        search()
    }

    internal fun clear() {
        stop()
        notes = null
        index = null
        mutableState.value = SearchState()
    }

    private fun stop() {
        indexing?.cancel()
        searching?.cancel()
    }

    private fun search() {
        searching?.cancel()
        val notes = notes ?: return
        val text = state.value.query
        if (text.all(Char::isWebWhitespace)) return answer(SearchOutcome.All)
        val query = SearchQuery.parse(text)
        if (query.terms.isEmpty()) return answer(NoteSearch.filtered(query, notes, zone()))
        val index = index
        if (index == null) {
            // The results of this same query stay while a refresh is indexed. Another query's do not.
            val (_, outcome, answered) = state.value
            if (outcome !is SearchOutcome.Ranked || answered != text) answer(SearchOutcome.Pending)
            return
        }
        searching = scope.launch { answer(withContext(work) { NoteSearch.ranked(query, notes, index, zone()) }) }
    }

    private fun answer(outcome: SearchOutcome) {
        mutableState.value = state.value.run { copy(outcome = outcome, answered = query) }
    }
}
