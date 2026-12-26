package com.yidhan.core.search

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** What matches what, in what order, and what is marked. The fixture has more (`SearchFixtureTest`). */
class NoteSearchTest {
    // Where it should not match

    @Test
    fun `a locked note matches no text, and is still found by its pin, tag and date`() {
        val locked = note(1, "Sealed title", "<p>Sealed words</p>", pinned = true, tags = listOf("Journal"), isLocked = true)
        val notes = listOf(locked, note(2, "Open"))
        for (query in listOf("sealed", "\"sealed words\"", "untitled", "content", locked.id.value, "a0000000", "\"\" x", "journal", "sealed is:pinned")) {
            assertEquals(emptyList(), found(notes, query), query)
        }
        assertEquals(listOf(1), found(notes, "is:pinned tag:journal after:2026-05"))
    }

    @Test
    fun `ids, tags, markup and the card's own words are not text to find`() {
        val notes = listOf(note(1, content = "<p><a href=\"https://example.com/hidden\">Shown</a></p><script>dropped()</script>", tags = listOf("Journal")), note(2))
        for (query in listOf("a0000000", "journal", "href", "hidden", "strong", "dropped", "untitled", "content")) {
            assertEquals(emptyList(), found(notes, query), query)
        }
        assertEquals(listOf(1), found(notes, "shown"))
    }

    @Test
    fun `one letter finds only a word of one letter`() {
        val notes = listOf(note(1, "Alpha"), note(2, content = "<p>Apricot</p>"), note(3, "Plan a"))
        assertEquals(listOf(3), found(notes, "a"))
        assertEquals(listOf(1), found(notes, "al"))
    }

    @Test
    fun `an edit is allowed from four letters, and two from eight`() {
        val notes = listOf(note(1, "Harvest"), note(2, "Notebook"))
        assertEquals(emptyList(), found(notes, "hxr"))
        assertEquals(listOf(1), found(notes, "harvst"))
        assertEquals(emptyList(), found(notes, "hxrvxst"))
        assertEquals(listOf(2), found(notes, "notxbxok"))
        // Two letters in the wrong order are two edits.
        assertEquals(emptyList(), found(notes, "havrest"))
    }

    @Test
    fun `a quoted phrase is matched whole, with no edits and no longer words`() {
        val notes = listOf(note(1, content = "<p>An Exact Phrase remains.</p>"), note(2, content = "<p>Exact words, not the phrase.</p>"), note(3, "Harvesting"))
        assertEquals(listOf(1), found(notes, "\"exact phrase\""))
        assertEquals(emptyList(), found(notes, "\"harvest\""))
        assertEquals(emptyList(), found(notes, "\"exact phrases\""))
    }

    @Test
    fun `every term must be in the note, and every filter must allow it`() {
        val notes = listOf(
            note(1, "Quiet harvest", "<p>golden field</p>", tags = listOf("Journal")),
            note(2, "Quiet room", "<p>stillness</p>", tags = listOf("Journal")),
            note(3, "Quiet field"),
        )
        assertEquals(setOf(1, 3), found(notes, "quiet field").toSet())
        assertEquals(listOf(1), found(notes, "tag:journal quiet field"))
        assertEquals(emptyList(), found(notes, "tag:journal tag:work quiet"))
        assertEquals(emptyList(), found(notes, ","))
    }

    // Order

    @Test
    fun `a title match comes before any match in the text, and a tie is by id`() {
        val notes = listOf(note(1, "Other", "<p>Soup soup soup soup.</p>"), note(3, "A long title that has soup once in many words"), note(2, "A long title that has soup once in many words"))
        assertEquals(listOf(2, 3, 1), found(notes, "soup"))
    }

    /** From `calcBM25Score`, run in node. */
    @Test
    fun `the score is MiniSearch's`() {
        assertEquals(1.0397207708399179, NoteSearchIndex.bm25(1, 1, 2, 2, 2.0), 1e-15)
        assertEquals(2.184156243057587, NoteSearchIndex.bm25(3, 2, 7, 9, 5.285714285714286), 1e-15)
    }

    // Words and text

    @Test
    fun `text splits where MiniSearch splits it`() {
        for ((text, tokens) in mapOf(
            "" to listOf(""), "," to listOf("", ""), "Hello, world." to listOf("Hello", "world", ""), "a,,b" to listOf("a", "b"),
            "tab\tstays" to listOf("tab\tstays"), "line\nbreak\u2029para\u00A0nbsp" to listOf("line", "break", "para", "nbsp"),
            "a+b=c $5" to listOf("a+b=c", "$5"), "🌱\uD800\uDD00leaf" to listOf("🌱", "leaf"),
        )) assertEquals(tokens, SearchText.rawTokens(text), text)
    }

    @Test
    fun `a note's text keeps its blocks apart and its words together`() {
        for ((html, text) in mapOf(
            "" to "", "<p></p>" to "",
            "<p>Hello <strong>bo</strong>ld.</p>" to "Hello bold.",
            "<p>apple</p><p>pear</p>" to "apple\npear",
            "<ul><li><p>one</p><ul><li><p>two</p></li></ul></li></ul><strong>three</strong><h2>four</h2>" to "one\ntwo\nthree\nfour",
            "<p>one<br>two</p><hr><pre><code>a\n  b</code></pre>" to "one\ntwo\na\n  b",
            "<p>a&amp;b &lt;c&gt; f&nbsp;g</p>" to "a&b <c> f\u00A0g",
            "<p>keep</p><script>drop()</script><style>p{}</style><p>this</p>" to "keep\nthis",
        )) assertEquals(text, SearchText.plainText(html), html)
    }

    @Test
    fun `Tamil words are found, whole and from their start`() {
        val notes = listOf(note(1, "திருக்குறள்", "<p>அகர முதல எழுத்தெல்லாம்</p>"))
        for (query in listOf("திருக்குறள்", "திரு", "முதல", "\"அகர முதல\"")) assertEquals(listOf(1), found(notes, query), query)
    }

    // What is marked

    private fun runs(vararg runs: Pair<String, Boolean>) = runs.map { SearchTextRun(it.first, it.second) }
    private val List<SearchTextRun>.text get() = joinToString("") { it.text }

    @Test
    fun `matches are marked in any case, and overlapping ones once`() {
        assertEquals(runs("Harvest" to true, " the " to false, "harvest" to true), SearchText.highlight("Harvest the harvest", listOf("harvest")))
        assertEquals(runs("gardening" to true), SearchText.highlight("gardening", listOf("garden", "dening")))
        assertEquals(runs("Plain" to false), SearchText.highlight("Plain", emptyList()))
        // "İ" is longer in lowercase, so nothing is marked rather than the wrong letters.
        assertEquals(runs("İstanbul harvest" to false), SearchText.highlight("İstanbul harvest", listOf("harvest")))
    }

    @Test
    fun `a snippet has 24 characters on each side of a match`() {
        val snippet = assertNotNull(SearchText.snippet("x".repeat(40) + " harvest " + "y".repeat(40), listOf("harvest")))
        assertEquals("…" + "x".repeat(23) + " harvest " + "y".repeat(23) + "…", snippet.text)
        assertEquals(listOf("harvest"), snippet.filter { it.isMatch }.map { it.text })
        val two = assertNotNull(SearchText.snippet("one " + "x".repeat(80) + " one", listOf("one")))
        assertEquals("one " + "x".repeat(23) + "… …" + "x".repeat(23) + " one", two.text)
        assertNull(SearchText.snippet("Plain", listOf("harvest")))
    }

    @Test
    fun `a snippet never splits an emoji or a Tamil letter, and a long note's stays short`() {
        for (letter in listOf("🌱", "👩‍🌾", "கி")) {
            val text = letter.repeat(20)
            val snippet = assertNotNull(SearchText.snippet("a$text harvest $text", listOf("harvest"))).text.trim('…')
            assertEquals("", snippet.replace("harvest", "").replace(letter, "").trim('a', ' '), letter)
        }
        assertTrue(assertNotNull(SearchText.snippet("a word ".repeat(100_000), listOf("a"))).text.length < 5_000)
        assertTrue(assertNotNull(SearchText.snippet(("a word " + "x".repeat(90)).repeat(10_000), listOf("a"))).text.length < 1_000)
    }

    @Test
    fun `an untitled note's snippet leaves out the line its card shows as the title`() {
        val untitled = note(1, content = "<p>Harvest moon</p><p>Then the harvest supper</p>")
        val match = assertIs<SearchOutcome.Ranked>(ask(listOf(untitled), "harvest")).matches.getValue(untitled.id)
        assertEquals("Then the harvest supper", match.snippet()?.text)
        assertEquals("Harvest", match.highlight("Harvest moon").first().text)
        val only = note(2, content = "<p>Harvest moon</p>")
        assertNull(assertIs<SearchOutcome.Ranked>(ask(listOf(only), "harvest")).matches.getValue(only.id).snippet())
        // The card cuts this one, so the match could be out of sight.
        val long = "word ".repeat(30) + "harvest"
        assertEquals(long, SearchText.snippetSource("", long))
    }

    @Test
    fun `nothing prints a note or a query`() {
        val outcome = ask(listOf(note(1, "Harvest", "<p>Harvest supper</p>")), "harvest")
        val match = assertIs<SearchOutcome.Ranked>(outcome).matches.values.single()
        for (printed in listOf(outcome, match, SearchState("harvest", outcome), match.snippet(), match.highlight("Harvest"))) {
            assertFalse("harvest" in printed.toString().lowercase())
        }
    }
}
