package com.yidhan.core.crypto

/**
 * Base64 as the web's `src/lib/base64.ts` reads and writes it.
 *
 * The web decodes with `atob`, which drops ASCII whitespace, accepts missing padding and
 * ignores spare bits in the last character. `java.util.Base64`'s decoder refuses the first
 * and its MIME decoder skips far more, so the decoder is written here. The encoder is
 * `java.util.Base64`, never `android.util.Base64`, which breaks lines at 76 characters.
 */
object Base64 {
    private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    private val SEXTETS = IntArray(128) { ALPHABET.indexOf(it.toChar()) }

    fun encode(bytes: ByteArray): String = java.util.Base64.getEncoder().encodeToString(bytes)

    /** Decodes as `atob` does. Null where `atob` throws. */
    fun decode(text: String): ByteArray? {
        val input = StringBuilder(text.length)
        for (char in text) if (char !in ASCII_WHITESPACE) input.append(char)
        var length = input.length
        if (length % 4 == 0) {
            repeat(2) { if (length > 0 && input[length - 1] == '=') length-- }
        }
        if (length % 4 == 1) return null

        // Up to 4 spare bits are left over at the end. `atob` drops them unchecked.
        val output = ByteArray(length / 4 * 3 + maxOf(length % 4 - 1, 0))
        var written = 0
        var buffer = 0
        var bits = 0
        for (index in 0 until length) {
            val char = input[index]
            val sextet = if (char.code < SEXTETS.size) SEXTETS[char.code] else -1
            if (sextet < 0) return null
            buffer = (buffer shl 6) or sextet
            bits += 6
            if (bits >= 8) {
                bits -= 8
                output[written++] = (buffer ushr bits).toByte()
                buffer = buffer and ((1 shl bits) - 1)
            }
        }
        return output
    }

    /** URL-safe alphabet, no padding: share tokens and share keys only. */
    fun encodeUrl(bytes: ByteArray): String =
        java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

    /** Decodes as the web's `fromBase64Url` does. Null where that throws. */
    fun decodeUrl(text: String): ByteArray? {
        val standard = text.replace('-', '+').replace('_', '/')
        return when (standard.length % 4) {
            1 -> null
            2 -> decode("$standard==")
            3 -> decode("$standard=")
            else -> decode(standard)
        }
    }

    /** Tab, line feed, form feed, carriage return, space. Not vertical tab. */
    private const val ASCII_WHITESPACE = "\t\n\u000C\r "
}
