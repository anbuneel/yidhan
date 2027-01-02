package com.yidhan.core.vault

import java.security.SecureRandom

/**
 * The passphrase setup suggests (`src/lib/passphraseGenerator.ts`).
 *
 * Six words drawn uniformly from the web's list, joined by hyphens:
 * `maple-orbit-velvet-harbor-candle-ripple`. With 1,831 words that is about 65 bits. Every
 * result has two character classes and at least 23 characters, so it passes
 * [PassphrasePolicy].
 *
 * The list ships as `passphrase-words.txt`, a copy of `src/data/passphraseWords.ts`;
 * `PassphraseSuggestionTest` fails when the two differ.
 *
 * A suggestion is a secret. Nothing here logs, stores or sends it.
 */
object PassphraseSuggestion {
    const val WORD_COUNT = 6
    const val SEPARATOR = "-"

    /** The length of the web's list. A test checks it, so a change there fails until this moves. */
    internal const val EXPECTED_WORDS = 1831

    // From the root of the class path, so a shrinker that moves this class does not lose it.
    private const val WORDS_FILE = "com/yidhan/core/vault/passphrase-words.txt"

    /** The web's list in its order. Empty when the file is missing or is not that list. */
    internal val words: List<String> by lazy { usable(loadWords()) }

    /**
     * A new suggestion. Null when the bundled list is missing or not the expected one: then
     * offer nothing and ask for a passphrase of the reader's own.
     */
    fun make(): String? {
        val random = SecureRandom()
        return make(words) { random.nextInt() }
    }

    /**
     * [next] gives 32 random bits. Null unless [words] is the whole list: six words from a
     * shorter one would still pass the policy, with far fewer bits.
     */
    internal fun make(words: List<String>, next: () -> Int): String? {
        if (usable(words).isEmpty()) return null
        return List(WORD_COUNT) { words[uniformIndex(words.size, next)] }.joinToString(SEPARATOR)
    }

    /**
     * Whether [passphrase] is one this could have made: six words of the list, joined by hyphens
     * (`isGeneratedPassphrase`). Setup asks this before it leaves out the recovery key.
     */
    fun isSuggestion(passphrase: CharSequence): Boolean {
        val parts = passphrase.split(SEPARATOR)
        return parts.size == WORD_COUNT && parts.all { it in wordSet }
    }

    private val wordSet by lazy { words.toSet() }

    /**
     * An index below [count], by rejection sampling: a value in the last, partial block of
     * 2^32 is drawn again, so no word is likelier than another.
     */
    internal fun uniformIndex(count: Int, next: () -> Int): Int {
        require(count >= 1) { "count starts at 1" }
        val range = 1L shl 32
        val limit = range - range % count
        while (true) {
            val value = next().toLong() and 0xFFFF_FFFFL
            if (value < limit) return (value % count).toInt()
        }
    }

    /** [words] when it could be the expected list, otherwise empty. */
    internal fun usable(words: List<String>): List<String> {
        val whole = words.size == EXPECTED_WORDS &&
            words.toSet().size == words.size &&
            words.all { word -> word.length in 3..8 && word.all { it in 'a'..'z' } }
        return if (whole) words else emptyList()
    }

    /** One word a line. Blank lines and lines that start with `#` (the licence) are skipped. */
    internal fun parse(text: String): List<String> =
        text.lines().map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }

    private fun loadWords(): List<String> {
        val loader = PassphraseSuggestion::class.java.classLoader ?: return emptyList()
        val stream = loader.getResourceAsStream(WORDS_FILE) ?: return emptyList()
        return parse(stream.use { it.readBytes().decodeToString() })
    }
}
