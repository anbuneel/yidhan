package com.yidhan.core.search

import java.time.ZoneOffset
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertEquals

/** The grammar of `src/utils/searchQuery.ts`. The first five are the web's own cases (`searchQuery.test.ts`). */
class SearchQueryTest {
    private fun terms(vararg values: String) = values.map { SearchTerm(it) }

    @Test
    fun `every operator is taken out of the free text`() = assertEquals(
        SearchQuery(listOf("journal"), true, listOf("2026-03"), listOf("2026-03-01"), listOf(SearchTerm("quiet"), SearchTerm("exact phrase", quoted = true))),
        SearchQuery.parse("tag:Journal is:pinned before:2026-03 after:2026-03-01 quiet \"exact phrase\""),
    )

    @Test
    fun `a tag of several words is quoted`() = assertEquals(listOf("daily journal"), SearchQuery.parse("tag:\"Daily Journal\"").tags)

    @Test
    fun `an operator whose value does not read is ignored and is not text`() =
        assertEquals(SearchQuery(), SearchQuery.parse("tag: before:notadate is:archived is: tag:\"   \""))

    @Test
    fun `an operator inside quotes is text`() =
        assertEquals(SearchQuery(terms = listOf(SearchTerm("tag:journal", quoted = true))), SearchQuery.parse("\"tag:journal\""))

    @Test
    fun `a date that does not exist is ignored`() {
        val bad = listOf("2026-02-30", "2026-13", "2026-00", "2026-1", "2026-01-1", "26-01", "2026-01-01-01", "2026-04-31", "2023-02-29", "２０２６-01", "٢٠٢٦-٠١")
        for (date in bad) assertEquals(SearchQuery(), SearchQuery.parse("before:$date after:$date"), date)
        assertEquals(listOf("2024-02-29"), SearchQuery.parse("before:2024-02-29").before)
    }

    @Test
    fun `an operator's name is in any case, and an unknown one is text`() = assertEquals(
        SearchQuery(tags = listOf("work"), pinnedOnly = true, terms = terms("note:fake", "10:30", "tag")),
        SearchQuery.parse("TAG:Work IS:PINNED note:fake 10:30 tag"),
    )

    @Test
    fun `a tag is trimmed, and is at most twenty characters`() {
        assertEquals(listOf("journal"), SearchQuery.parse("tag:\"  Journal  \"").tags)
        assertEquals(1, SearchQuery.parse("tag:" + "a".repeat(20)).tags.size)
        assertEquals(0, SearchQuery.parse("tag:" + "a".repeat(21)).tags.size)
    }

    @Test
    fun `a quote inside a word starts no phrase, and one left open runs to the end`() {
        assertEquals(terms("abc de", "f"), SearchQuery.parse("ab\"c d\"e f").terms)
        assertEquals(listOf(SearchTerm("open phrase tag:x", quoted = true)), SearchQuery.parse("\"open phrase tag:x").terms)
        assertEquals(SearchQuery(), SearchQuery.parse("\"\" \""))
    }

    @Test
    fun `the web's spaces part words`() =
        assertEquals(terms("one", "two", "three", "four", "five"), SearchQuery.parse("one\u00A0two\u3000three\u2028four\tfive").terms)

    @Test
    fun `both bounds are inclusive, in the reader's time zone`() {
        val days = listOf("2026-03-14T23:59", "2026-03-15T00:01", "2026-03-15T23:59", "2026-03-16T00:01").mapIndexed { index, time ->
            note(index + 1, editedAt = newYorkTime(time))
        }
        assertEquals(listOf(1, 2, 3), found(days, "before:2026-03-15"))
        assertEquals(listOf(2, 3, 4), found(days, "after:2026-03-15"))
        assertEquals(listOf(2, 3), found(days, "after:2026-03-15 before:2026-03-15"))
        assertEquals(listOf(1, 2), found(days, "before:2026-03-15", ZoneOffset.UTC))
        assertEquals(listOf(1, 2, 3, 4), found(days, "before:2026-03 after:2026-03"))
        assertEquals(emptyList(), found(days, "after:2026-04"))
    }

    /** Arabic and Thai phones write other digits and other years. The query's are the web's. */
    @Test
    fun `the phone's language does not change a date or a letter's case`() {
        val march = note(1, "IDEAS", editedAt = newYorkTime("2026-03-15T12:00"), tags = listOf("IDEAS"))
        val april = note(2, "Other", editedAt = newYorkTime("2026-04-02T12:00"))
        val before = Locale.getDefault()
        try {
            for (tag in listOf("ar-EG-u-nu-arab", "th-TH-u-ca-buddhist-nu-thai", "tr-TR")) {
                Locale.setDefault(Locale.forLanguageTag(tag))
                assertEquals(listOf(1), found(listOf(march, april), "before:2026-03-15"), tag)
                assertEquals(listOf(2), found(listOf(march, april), "after:2026-04"), tag)
                assertEquals(listOf(1), found(listOf(march, april), "tag:ideas ideas"), tag)
            }
        } finally {
            Locale.setDefault(before)
        }
    }
}
