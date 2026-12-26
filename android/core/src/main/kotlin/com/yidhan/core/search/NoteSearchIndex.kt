package com.yidhan.core.search

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryNote
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.min
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * The words of the open library, after MiniSearch 7.2 with the options `useNoteSearch.ts` gives
 * it (`NoteSearchIndex.swift`). It holds the notes' text, so it is in memory only: never written
 * to disk, logged or put in saved state (`CLAUDE.md`, Library). [LibrarySearch] has the only copy.
 *
 * - Text splits at newlines, spaces and punctuation, and case does not matter.
 * - A word of two or more characters matches the words it starts. One of four or more also
 *   matches with one edit, and one of eight or more with two. A quoted phrase does neither.
 * - The score is BM25+ for each field, a title worth 8 times the content.
 *
 * MiniSearch adds up one word's matches in another order, so scores can differ in the last bits.
 */
internal class NoteSearchIndex private constructor(
    val documents: List<Document>,
    /** In the order of their text. */
    private val words: List<Word>,
    private val averageLengths: DoubleArray,
) {
    enum class Field(val boost: Double) { TITLE(8.0), CONTENT(1.0) }

    /** Both texts are the note's, in their own case. [lengths] is MiniSearch's, by field. */
    class Document(val id: LowercaseUuid, val title: String, val content: String, val lengths: IntArray)

    class Posting(val document: Int, val count: Int)

    class Word(val text: String) {
        /** By field, in the order of the documents. */
        val postings = Field.entries.map { mutableListOf<Posting>() }
    }

    /** A note that matches one term. [words] are those in the note, not in the query. */
    class Hit(var score: Double = 0.0, var isInTitle: Boolean = false, val words: MutableSet<String> = mutableSetOf())

    /** The notes that hold every word of [term], by their number in [documents]. */
    fun search(term: SearchTerm): Map<Int, Hit> {
        val asked = SearchText.words(term.value).ifEmpty { return emptyMap() }
        val hits = asked.map { searchWord(it, isExact = term.quoted) }.reduce { all, next ->
            all.keys.retainAll(next.keys)
            for ((document, hit) in all) next.getValue(document).let {
                hit.score += it.score
                hit.isInTitle = hit.isInTitle || it.isInTitle
                hit.words += it.words
            }
            all
        }
        val distinct = asked.toSet().size
        hits.values.forEach { it.score *= distinct }
        return hits
    }

    private fun searchWord(asked: String, isExact: Boolean): MutableMap<Int, Hit> {
        val hits = mutableMapOf<Int, Hit>()
        val first = words.binarySearchBy(asked) { it.text }.let { if (it < 0) -it - 1 else it }
        words.getOrNull(first)?.takeIf { it.text == asked }?.let { addTo(hits, it, 1.0) }
        if (isExact || asked.length < 2) return hits

        for (index in first until words.size) {
            val word = words[index]
            if (!word.text.startsWith(asked)) break
            val length = word.text.length
            if (length > asked.length) addTo(hits, word, 0.85 * length / (length + 0.3 * (length - asked.length)))
        }
        if (asked.length < 4) return hits

        val most = if (asked.length < 8) 1 else 2
        for (word in words) {
            if (abs(word.text.length - asked.length) > most || word.text.startsWith(asked)) continue
            val distance = editDistance(asked, word.text, most) ?: continue
            addTo(hits, word, 0.65 * word.text.length / (word.text.length + distance))
        }
        return hits
    }

    private fun addTo(hits: MutableMap<Int, Hit>, word: Word, weight: Double) {
        for (field in Field.entries) {
            val postings = word.postings[field.ordinal]
            for (posting in postings) {
                val length = documents[posting.document].lengths[field.ordinal]
                val score = bm25(posting.count, postings.size, documents.size, length, averageLengths[field.ordinal])
                hits.getOrPut(posting.document, ::Hit).apply {
                    this.score += weight * field.boost * score
                    if (field == Field.TITLE) isInTitle = true
                    words += word.text
                }
            }
        }
    }

    companion object {
        /** Leaves locked notes out: they have no text. Stops when it is cancelled, so a lock leaves nothing behind. */
        suspend fun build(notes: List<LibraryNote>): NoteSearchIndex {
            val documents = mutableListOf<Document>()
            val words = HashMap<String, Word>()
            val averages = DoubleArray(Field.entries.size)
            for (note in notes) {
                currentCoroutineContext().ensureActive()
                val text = note.opened?.text ?: continue
                val content = SearchText.plainText(text.content)
                val number = documents.size
                val lengths = Field.entries.map { field ->
                    val tokens = SearchText.rawTokens(if (field == Field.TITLE) text.title else content)
                    for ((word, count) in tokens.filter(String::isNotEmpty).groupingBy(String::lowercase).eachCount()) {
                        words.getOrPut(word) { Word(word) }.postings[field.ordinal] += Posting(number, count)
                    }
                    tokens.toSet().size
                }
                lengths.forEachIndexed { field, length -> averages[field] = (averages[field] * number + length) / (number + 1) }
                documents += Document(note.id, text.title, content, lengths.toIntArray())
            }
            currentCoroutineContext().ensureActive()
            return NoteSearchIndex(documents, words.values.sortedBy { it.text }, averages)
        }

        /** `calcBM25Score` with k 1.2, b 0.7 and d 0.5. */
        fun bm25(count: Int, matching: Int, total: Int, length: Int, averageLength: Double): Double {
            val rarity = ln(1 + (total - matching + 0.5) / (matching + 0.5))
            return rarity * (0.5 + count * (1.2 + 1) / (count + 1.2 * (1 - 0.7 + 0.7 * length / averageLength)))
        }

        /** Letters added, dropped or replaced to turn [a] into [b], or null when that is over [most]. */
        fun editDistance(a: String, b: String, most: Int): Int? {
            var previous = IntArray(b.length + 1) { it }
            var current = IntArray(b.length + 1)
            for (i in 1..a.length) {
                current[0] = i
                for (j in 1..b.length) {
                    val replaced = previous[j - 1] + if (a[i - 1] == b[j - 1]) 0 else 1
                    current[j] = min(replaced, min(previous[j], current[j - 1]) + 1)
                }
                if (current.min() > most) return null
                previous = current.also { current = previous }
            }
            return previous[b.length].takeIf { it <= most }
        }
    }
}
