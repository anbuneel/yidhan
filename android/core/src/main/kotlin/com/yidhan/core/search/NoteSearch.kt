package com.yidhan.core.search

import com.yidhan.core.library.LibraryNote
import java.time.ZoneId

/** Why a note is in the results: what to mark in its title and text. */
class SearchMatch(
    /** The note's own words that matched, or a quoted phrase. */
    val terms: Set<String>,
    private val title: String,
    /** The note's plain text. */
    private val content: String,
) {
    fun highlight(title: String): List<SearchTextRun> = SearchText.highlight(title, terms)

    /** The text around each match, or null when only the title matched. */
    fun snippet(): List<SearchTextRun>? = SearchText.snippet(SearchText.snippetSource(title, content), terms)

    /** Never prints the note. */
    override fun toString() = "SearchMatch"
}

/** The ranking and the filters of `useNoteSearchResults` in `useNoteSearch.ts`. */
internal object NoteSearch {
    /** A query with operators only. A locked note can be in it: it has a pin, tags and a date. */
    fun filtered(query: SearchQuery, notes: List<LibraryNote>, zone: ZoneId) =
        SearchOutcome.Filtered(notes.filter { query.allows(it, zone) })

    /** The notes that match every term: those with more terms in the title first, then by score, then by id. */
    fun ranked(query: SearchQuery, notes: List<LibraryNote>, index: NoteSearchIndex, zone: ZoneId): SearchOutcome.Ranked {
        val byId = notes.associateBy { it.id }
        val matches = query.terms.map { hits(it, index) }.reduceOrNull { all, next ->
            all.keys.retainAll(next.keys)
            for ((document, hit) in all) next.getValue(document).let {
                hit.score += it.score
                hit.titles += it.titles
                hit.terms += it.terms
            }
            all
        }.orEmpty()
        val shown = matches.entries
            .sortedWith(compareByDescending<Map.Entry<Int, Ranked>> { it.value.titles }.thenByDescending { it.value.score }.thenBy { index.documents[it.key].id.value })
            .mapNotNull { (number, hit) ->
                val document = index.documents[number]
                val note = byId[document.id]?.takeIf { it.opened != null && query.allows(it, zone) } ?: return@mapNotNull null
                note to SearchMatch(hit.terms, document.title, document.content)
            }
        return SearchOutcome.Ranked(shown.map { it.first }, shown.associate { (note, match) -> note.id to match })
    }

    private class Ranked(var score: Double, var titles: Int, val terms: MutableSet<String>)

    private fun hits(term: SearchTerm, index: NoteSearchIndex): MutableMap<Int, Ranked> {
        val hits = mutableMapOf<Int, Ranked>()
        for ((number, hit) in index.search(term)) {
            val document = index.documents[number]
            val isInTitle = if (term.quoted) term.normalized in document.title.lowercase() else hit.isInTitle
            // Its words are all in the note, but perhaps not together.
            if (term.quoted && !isInTitle && term.normalized !in document.content.lowercase()) continue
            hits[number] = Ranked(hit.score, if (isInTitle) 1 else 0, if (term.quoted) mutableSetOf(term.normalized) else hit.words)
        }
        return hits
    }
}
