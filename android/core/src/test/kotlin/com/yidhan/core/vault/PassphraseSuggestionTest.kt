package com.yidhan.core.vault

import java.io.File
import java.security.SecureRandom
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The suggested passphrase in setup (`src/lib/passphraseGenerator.ts`). */
class PassphraseSuggestionTest {
    private val words = PassphraseSuggestion.words

    /** Gives out [values] in order, and counts the draws. */
    private class Source(vararg values: Long) : () -> Int {
        private val values = values.toList()
        var draws = 0
        override fun invoke() = values[draws++].toInt()
    }

    // Where it must offer nothing, or draw again

    @Test
    fun `a value in the last partial block is drawn again`() {
        val limit = (1L shl 32) - (1L shl 32) % 1831
        assertTrue(limit < 1L shl 32)
        val source = Source(0xFFFF_FFFF, limit, 5)
        assertEquals(5, PassphraseSuggestion.uniformIndex(1831, source))
        assertEquals(3, source.draws)
        // Just under the limit is kept.
        assertEquals(1830, PassphraseSuggestion.uniformIndex(1831, Source(limit - 1)))
        // A count that divides 2^32 rejects nothing.
        assertEquals(1023, PassphraseSuggestion.uniformIndex(1024, Source(0xFFFF_FFFF)))
        assertEquals(0, PassphraseSuggestion.uniformIndex(1, Source(0xFFFF_FFFF)))
    }

    @Test
    fun `a list that is not the whole one offers nothing`() {
        val wrong = listOf(emptyList(), words.take(1), words.take(1830), words + "extra", words.dropLast(1) + words[0], words.dropLast(1) + "Bad")
        for (list in wrong) {
            val source = Source(1, 2, 3, 4, 5, 6)
            assertNull(PassphraseSuggestion.make(list, source), "${list.size} words")
            assertEquals(0, source.draws)
        }
    }

    // The list and the draw

    @Test
    fun `the bundled list is the web's, word for word and in order`() {
        val source = File("../../src/data/passphraseWords.ts").readText()
        val web = source.substringAfter("Object.freeze(`").substringBefore("`.trim().split('\\n')").trim().lines()
        assertEquals(PassphraseSuggestion.EXPECTED_WORDS, web.size)
        assertEquals(web, words)
        assertEquals(listOf("maple", "orbit"), PassphraseSuggestion.parse("# a note\r\n\nmaple\n  orbit \n#x\n"))
    }

    @Test
    fun `six words joined by hyphens, in the order drawn`() {
        val made = PassphraseSuggestion.make(words, Source(0, 1, 2, 1830, 1831, 1831 * 2 + 7))
        assertEquals(listOf(0, 1, 2, 1830, 0, 7).joinToString("-") { words[it] }, made)
    }

    @Test
    fun `every suggestion passes the policy`() {
        // The shortest one there can be: six three-letter words.
        assertNull(PassphrasePolicy.validate(List(6) { "abc" }.joinToString("-")))
        val made = List(2000) { assertNotNull(PassphraseSuggestion.make()) }
        for (suggestion in made) assertNull(PassphrasePolicy.validate(suggestion))
        // 65 bits: 2000 draws never repeat.
        assertEquals(made.size, made.toSet().size)
    }

    @Test
    fun `the draw is roughly uniform`() {
        val random = SecureRandom()
        val counts = IntArray(7)
        repeat(70_000) { counts[PassphraseSuggestion.uniformIndex(7) { random.nextInt() }]++ }
        // 10,000 each; 600 is more than six standard deviations.
        assertTrue(counts.all { abs(it - 10_000) < 600 }, counts.toList().toString())
    }
}
