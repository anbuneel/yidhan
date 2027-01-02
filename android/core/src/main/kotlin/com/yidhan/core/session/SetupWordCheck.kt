package com.yidhan.core.session

import com.yidhan.core.vault.PassphraseSuggestion
import java.security.SecureRandom

/**
 * Step 2 of setup for a suggested passphrase: two of its six words, typed back
 * (`src/components/PassphraseCheck.tsx`). It catches a reader who kept nothing. It cannot prove
 * that they did, so no copy says so.
 *
 * It holds the passphrase, so it is a secret: in memory only, and gone with the setup.
 */
internal class SetupWordCheck private constructor(val passphrase: String, /** Two different ones, from 0, in reading order. */ val positions: List<Int>) {
    /** Ignores case and the spaces around a word. A keyboard adds both. */
    fun matches(typed: List<String>): Boolean {
        val words = passphrase.split(PassphraseSuggestion.SEPARATOR)
        return typed.size == positions.size && positions.zip(typed).all { (position, text) -> text.trim().lowercase() == words[position] }
    }

    companion object {
        /** Null unless [passphrase] is a suggestion. */
        fun of(passphrase: String): SetupWordCheck? {
            if (!PassphraseSuggestion.isSuggestion(passphrase)) return null
            val random = SecureRandom()
            return SetupWordCheck(passphrase, pick { random.nextInt() })
        }

        /** `pickTwoWords`: each pair of positions is as likely as another. [next] gives 32 random bits. */
        internal fun pick(next: () -> Int): List<Int> {
            val first = PassphraseSuggestion.uniformIndex(PassphraseSuggestion.WORD_COUNT, next)
            val other = PassphraseSuggestion.uniformIndex(PassphraseSuggestion.WORD_COUNT - 1, next)
            return listOf(first, if (other >= first) other + 1 else other).sorted()
        }
    }
}
