package com.yidhan.core.crypto

class NoteValidationException(val reason: Reason) : Exception(reason.name) {
    enum class Reason {
        TITLE_TOO_LONG,
        CONTENT_TOO_LONG,

        /** Half an emoji. A note stored with one reads as locked on the phones. */
        UNPAIRED_SURROGATE,
    }
}

/**
 * The limits the web puts on a note before it encrypts it (`src/utils/validation.ts`).
 * Lengths are UTF-16 code units, which `String.length` counts in Kotlin and JavaScript alike.
 */
object NoteValidation {
    const val MAX_TITLE_LENGTH = 200
    const val MAX_CONTENT_LENGTH = 500_000

    /** The title as stored: trimmed, plain text, not escaped. Over 200 after the trim throws. */
    fun validatedTitle(title: String): String {
        val trimmed = ecmaScriptTrim(title)
        if (trimmed.length > MAX_TITLE_LENGTH) throw NoteValidationException(NoteValidationException.Reason.TITLE_TOO_LONG)
        return trimmed
    }

    fun checkContentLength(content: String) {
        if (content.length > MAX_CONTENT_LENGTH) {
            throw NoteValidationException(NoteValidationException.Reason.CONTENT_TOO_LONG)
        }
    }

    /**
     * JavaScript's `trim`. Kotlin's `trim()` is not the same: it removes U+001C to U+001F,
     * which JavaScript keeps, and keeps U+FEFF, which JavaScript removes.
     */
    internal fun ecmaScriptTrim(text: String): String = text.trim(::isEcmaScriptWhitespace)

    /** ECMAScript's `\s`, and what `trim` removes: the same set. */
    internal fun isEcmaScriptWhitespace(char: Char): Boolean = when (char) {
        in '\u0009'..'\u000D', // tab, line feed, vertical tab, form feed, carriage return
        ' ', '\u00A0', '\u1680', in '\u2000'..'\u200A',
        '\u2028', '\u2029', '\u202F', '\u205F', '\u3000', '\uFEFF',
        -> true
        else -> false
    }
}

/**
 * A title and content inside the web's limits. [NoteCipher.encrypt] takes only this, so a
 * title too long for the web cannot be stored. The content is not sanitized here.
 */
class ValidatedNote(title: String, val content: String) {
    /** The trimmed title. */
    val title: String = NoteValidation.validatedTitle(title)

    init {
        NoteValidation.checkContentLength(content)
        // This app and the iPhone app would show such a note locked. The save fails instead, and
        // the words stay on screen. The web puts U+FFFD in its place (`wellFormed.ts`).
        if (this.title.hasUnpairedSurrogate() || content.hasUnpairedSurrogate()) {
            throw NoteValidationException(NoteValidationException.Reason.UNPAIRED_SURROGATE)
        }
    }

    override fun toString() = "ValidatedNote"
}
