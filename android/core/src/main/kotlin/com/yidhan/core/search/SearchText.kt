package com.yidhan.core.search

import com.yidhan.core.library.NotePreview
import com.yidhan.core.notehtml.NoteHtmlParser
import java.text.BreakIterator
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode
import org.jsoup.select.NodeFilter
import org.jsoup.select.NodeFilter.FilterResult

/** A piece of a title or a snippet. A match is drawn marked. */
data class SearchTextRun(val text: String, val isMatch: Boolean) {
    /** Never prints the note. */
    override fun toString() = "SearchTextRun"
}

/** Text rules for search: MiniSearch's words, a note's plain text, and `src/utils/searchText.ts`. */
internal object SearchText {
    /** Units of text kept on each side of a match. */
    private const val CONTEXT = 24

    /** A card shows five lines at most. No window is added to a snippet this long. */
    private const val SNIPPET_MAX = 400

    /**
     * MiniSearch's `text.split(/[\n\r\p{Z}\p{P}]+/u)`, with JavaScript's empty strings at the
     * ends. They count in a field's length, so they matter to the score.
     */
    fun rawTokens(text: String): List<String> {
        val tokens = mutableListOf<String>()
        var start = 0
        var index = 0
        while (index < text.length) {
            if (!isSeparator(text.codePointAt(index))) {
                index += Character.charCount(text.codePointAt(index))
                continue
            }
            tokens += text.substring(start, index)
            while (index < text.length && isSeparator(text.codePointAt(index))) index += Character.charCount(text.codePointAt(index))
            start = index
        }
        return tokens + text.substring(start)
    }

    fun words(text: String): List<String> = rawTokens(text).filter(String::isNotEmpty).map(String::lowercase)

    /** A tab is not one, as on the web. */
    private fun isSeparator(codePoint: Int) = codePoint == '\n'.code || codePoint == '\r'.code || when (Character.getType(codePoint).toByte()) {
        Character.SPACE_SEPARATOR, Character.LINE_SEPARATOR, Character.PARAGRAPH_SEPARATOR,
        Character.CONNECTOR_PUNCTUATION, Character.DASH_PUNCTUATION, Character.START_PUNCTUATION, Character.END_PUNCTUATION,
        Character.INITIAL_QUOTE_PUNCTUATION, Character.FINAL_QUOTE_PUNCTUATION, Character.OTHER_PUNCTUATION,
        -> true
        else -> false
    }

    /**
     * The text of a stored note, after the web's `htmlToPlainText`. As on the iPhone, blocks are
     * kept apart by a newline: the web runs them together, so `<p>apple</p><p>pear</p>` is
     * "applepear" there and a search for "pear" misses it.
     */
    fun plainText(html: String): String {
        val text = StringBuilder()
        var isNewLine = false
        Jsoup.parseBodyFragment(html).body().filter(object : NodeFilter {
            override fun head(node: Node, depth: Int): FilterResult {
                if (node is Element && NoteHtmlParser.isDropped(node.normalName())) return FilterResult.SKIP_ENTIRELY
                if (startsLine(node)) isNewLine = true
                if (node is TextNode && node.wholeText.isNotEmpty()) {
                    if (isNewLine && text.isNotEmpty()) text.append('\n')
                    text.append(node.wholeText)
                    isNewLine = false
                }
                return FilterResult.CONTINUE
            }

            override fun tail(node: Node, depth: Int): FilterResult {
                if (startsLine(node)) isNewLine = true
                return FilterResult.CONTINUE
            }
        })
        return text.toString()
    }

    private fun startsLine(node: Node) = node is Element && (node.isBlock || node.normalName() == "br")

    /** `findTextMatches`: every place a term is in [text], in any case. Matches that overlap are one. */
    private fun matches(text: String, terms: Collection<String>): List<IntRange> {
        val lower = text.lowercase()
        // "İ" is two characters in lowercase, and every place after it would be wrong.
        if (lower.length != text.length) return emptyList()
        val found = terms.map(String::lowercase).filter(String::isNotEmpty).toSet().flatMap { term ->
            generateSequence(lower.indexOf(term)) { lower.indexOf(term, it + term.length) }.takeWhile { it >= 0 }.map { it until it + term.length }
        }
        return merged(found.sortedBy { it.first }) { previous, next -> next.first <= previous.last }
    }

    private inline fun merged(ranges: List<IntRange>, isSame: (IntRange, IntRange) -> Boolean): List<IntRange> {
        val merged = mutableListOf<IntRange>()
        for (range in ranges) {
            val previous = merged.lastOrNull()
            if (previous != null && isSame(previous, range)) merged[merged.lastIndex] = previous.first..maxOf(previous.last, range.last) else merged += range
        }
        return merged
    }

    /** `highlightSearchText`, as pieces of text and not HTML. */
    fun highlight(text: String, terms: Collection<String>): List<SearchTextRun> = pieces(text, text.indices, matches(text, terms))

    private fun pieces(text: String, window: IntRange, matches: List<IntRange>): List<SearchTextRun> = buildList {
        var start = window.first
        for (match in matches) {
            if (match.first > start) add(SearchTextRun(text.substring(start, match.first), false))
            add(SearchTextRun(text.substring(match), true))
            start = match.last + 1
        }
        if (start <= window.last) add(SearchTextRun(text.substring(start, window.last + 1), false))
    }

    /**
     * `buildSearchSnippet`: each match with the text around it, "…" where text was cut. Null when
     * no term is in [text]. A cut never splits an emoji or a letter from its marks.
     */
    fun snippet(text: String, terms: Collection<String>): List<SearchTextRun>? {
        val matches = matches(text, terms).ifEmpty { return null }
        val characters = BreakIterator.getCharacterInstance().apply { setText(text) }
        fun start(at: Int) = if (at <= 0) 0 else if (characters.isBoundary(at)) at else characters.preceding(at)
        fun end(at: Int) = if (at >= text.length) text.length else if (characters.isBoundary(at)) at else characters.following(at)
        // Enough to fill the snippet: a one-letter term can be in a long note 10,000 times.
        val windows = merged(matches.take(SNIPPET_MAX).map { start(it.first - CONTEXT) until end(it.last + 1 + CONTEXT) }) { previous, next -> next.first <= previous.last + 1 }
        return buildList {
            var length = 0
            for (window in windows) {
                if (length >= SNIPPET_MAX) break
                val cut = (if (length > 0) " " else "") + (if (window.first > 0) "…" else "")
                if (cut.isNotEmpty()) add(SearchTextRun(cut, false))
                addAll(pieces(text, window, matches.filter { it.first in window }))
                if (window.last < text.lastIndex) add(SearchTextRun("…", false))
                length += window.last - window.first + 1
            }
        }
    }

    /**
     * A note's plain text on one line. A note with no title shows its first line as the title, so
     * that line is left out, unless the title had to be cut (`useNotePreview` on the web).
     */
    fun snippetSource(title: String, plainText: String): String {
        val lines = plainText.split('\n')
        val first = if (title.isEmpty()) lines.indexOfFirst(String::isNotBlank) else -1
        val isWhole = first >= 0 && lines[first].trim().length <= NotePreview.FIRST_LINE_MAX
        return (if (isWhole) lines.drop(first + 1) else lines).joinToString(" ")
    }
}
