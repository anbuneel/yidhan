package com.yidhan.core.vault

import java.nio.CharBuffer

/** A new passphrase the policy refuses. */
class PassphrasePolicyException(val violation: PassphrasePolicy.Violation) : Exception(violation.name)

/**
 * The rules a new passphrase must pass (`src/utils/passphrasePolicy.ts`). Setup and the
 * re-wrap check it themselves, so no caller can forget.
 *
 * Everything counts UTF-16 code units, as the web's `String.length` and its regular
 * expressions without the `u` flag do. One emoji is 2.
 */
object PassphrasePolicy {
    const val MINIMUM_LENGTH = 12
    private const val MINIMUM_SCORE = 2

    /** [score] is 1 to 4. "Too short" and "Weak" are both 1. */
    enum class Strength(val label: String, val score: Int) {
        TOO_SHORT("Too short", 1),
        WEAK("Weak", 1),
        FAIR("Fair", 2),
        GOOD("Good", 3),
        STRONG("Strong", 4),
    }

    /** [message] is the web's, word for word. */
    enum class Violation(val message: String) {
        TOO_SHORT("Passphrase must be at least $MINIMUM_LENGTH characters"),
        TOO_FEW_CHARACTER_CLASSES("Use a stronger passphrase. Mix words with spaces, numbers, or symbols."),
        TOO_WEAK("Use a stronger passphrase. Add length, spaces, numbers, or symbols."),
    }

    /** `evaluatePassphraseStrength`. Null for an empty passphrase. */
    fun strengthOf(passphrase: CharSequence): Strength? {
        val length = passphrase.length
        if (length == 0) return null
        if (length < MINIMUM_LENGTH) return Strength.TOO_SHORT

        // The web gives a point at 12, 16 and 20 characters and one for each character class
        // after the first. The point for 12 is always earned here, so that is one a class.
        val points = characterClasses(passphrase) + (if (length >= 16) 1 else 0) + (if (length >= 20) 1 else 0)
        return when {
            points <= 1 -> Strength.WEAK
            points <= 3 -> Strength.FAIR
            points <= 5 -> Strength.GOOD
            else -> Strength.STRONG
        }
    }

    /** `validatePassphrasePolicy`. Null when the passphrase passes. */
    fun validate(passphrase: CharSequence): Violation? {
        val strength = strengthOf(passphrase)
        return when {
            strength == null || strength == Strength.TOO_SHORT -> Violation.TOO_SHORT
            characterClasses(passphrase) < 2 -> Violation.TOO_FEW_CHARACTER_CLASSES
            strength.score < MINIMUM_SCORE -> Violation.TOO_WEAK
            else -> null
        }
    }

    /** Throws [PassphrasePolicyException] unless [passphrase] passes. Makes no copy of it. */
    internal fun require(passphrase: CharArray) {
        validate(CharBuffer.wrap(passphrase))?.let { throw PassphrasePolicyException(it) }
    }

    /**
     * How many of `[a-z]`, `[A-Z]`, `\d` and `[^A-Za-z0-9]` appear. All are ASCII ranges, so
     * `é`, a Tamil letter and each half of an emoji are all "other".
     */
    private fun characterClasses(passphrase: CharSequence): Int {
        var lower = 0
        var upper = 0
        var digit = 0
        var other = 0
        for (char in passphrase) {
            when (char) {
                in 'a'..'z' -> lower = 1
                in 'A'..'Z' -> upper = 1
                in '0'..'9' -> digit = 1
                else -> other = 1
            }
        }
        return lower + upper + digit + other
    }
}
