package com.yidhan.core.search

import com.yidhan.core.library.LibraryNote
import java.time.Instant
import java.time.YearMonth
import java.time.ZoneId

/** One free-text word of a query, or a quoted phrase. */
internal data class SearchTerm(val value: String, val quoted: Boolean = false) {
    val normalized = value.lowercase()
}

/**
 * A library query, split as `parseSearchQuery` in `src/utils/searchQuery.ts` splits it: the
 * operators `docs/ui-layout.md` lists, and the free text that is left. An operator with a value
 * that does not read is ignored. An unknown one is free text.
 */
internal data class SearchQuery(
    /** Lowercase. A note must have every one. */
    val tags: List<String> = emptyList(),
    val pinnedOnly: Boolean = false,
    /** `2026-03` or `2026-03-15`. */
    val before: List<String> = emptyList(),
    val after: List<String> = emptyList(),
    val terms: List<SearchTerm> = emptyList(),
) {
    /**
     * `matchesFilters` in `useNoteSearch.ts`. A date is the note's last edit in [zone], to the
     * day or the month the reader typed. Both bounds are inclusive.
     */
    fun allows(note: LibraryNote, zone: ZoneId): Boolean {
        if (pinnedOnly && !note.pinned) return false
        if (tags.isNotEmpty() && !note.tags.map { it.name.lowercase() }.containsAll(tags)) return false
        if (before.isEmpty() && after.isEmpty()) return true
        val edited = (note.editedAt ?: Instant.EPOCH).atZone(zone).toLocalDate().toString()
        return before.all { edited.take(it.length) <= it } && after.all { edited.take(it.length) >= it }
    }

    companion object {
        // Not \d: on Android that is any script's digits.
        private val date = Regex("([0-9]{4})-([0-9]{2})(?:-([0-9]{2}))?")

        fun parse(text: String): SearchQuery {
            val tags = mutableListOf<String>()
            val before = mutableListOf<String>()
            val after = mutableListOf<String>()
            val terms = mutableListOf<SearchTerm>()
            var pinnedOnly = false
            for (token in tokens(text)) {
                val value = token.value.substringAfter(':', "").trim(Char::isWebWhitespace)
                when (if (token.quoted) "" else token.value.substringBefore(':', "").lowercase()) {
                    // The web's limit on a tag's name.
                    "tag" -> if (value.length in 1..20) tags += value.lowercase()
                    "is" -> if (value.lowercase() == "pinned") pinnedOnly = true
                    "before" -> if (isDate(value)) before += value
                    "after" -> if (isDate(value)) after += value
                    else -> terms += token
                }
            }
            return SearchQuery(tags, pinnedOnly, before, after, terms)
        }

        /**
         * `tokenizeQuery`: whitespace ends a token outside quotes, and the quotes are dropped. A
         * token is quoted when it starts with one. A quote that is not closed runs to the end.
         */
        private fun tokens(text: String): List<SearchTerm> {
            val tokens = mutableListOf<SearchTerm>()
            var index = 0
            while (index < text.length) {
                if (text[index].isWebWhitespace()) {
                    index++
                    continue
                }
                val quoted = text[index] == '"'
                var inQuotes = false
                val value = StringBuilder()
                while (index < text.length && (inQuotes || !text[index].isWebWhitespace())) {
                    if (text[index] == '"') inQuotes = !inQuotes else value.append(text[index])
                    index++
                }
                if (value.isNotEmpty()) tokens += SearchTerm(value.toString(), quoted)
            }
            return tokens
        }

        /** A real month or day of the calendar. */
        private fun isDate(value: String): Boolean {
            val (year, month, day) = date.matchEntire(value)?.destructured ?: return false
            if (month.toInt() !in 1..12) return false
            return day.isEmpty() || day.toInt() in 1..YearMonth.of(year.toInt(), month.toInt()).lengthOfMonth()
        }
    }
}

/** JavaScript's `\s`, which the web splits a query on. */
internal fun Char.isWebWhitespace() = when (this) {
    in '\u0009'..'\u000D', ' ', '\u00A0', '\u1680', in '\u2000'..'\u200A', '\u2028', '\u2029', '\u202F', '\u205F', '\u3000', '\uFEFF' -> true
    else -> false
}
