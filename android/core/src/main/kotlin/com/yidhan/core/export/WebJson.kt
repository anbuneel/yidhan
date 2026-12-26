package com.yidhan.core.export

import java.time.Instant
import java.time.format.DateTimeFormatterBuilder
import java.time.temporal.ChronoUnit

/**
 * JSON text written as the web writes it (`WebJSON.swift`), so an export has the same bytes as
 * `exportNotesToJSON`: `JSON.stringify(data, null, 2)`.
 */
internal object WebJson {
    /**
     * A string as `JSON.stringify` writes it: `"`, `\`, the control characters and half
     * surrogate pairs escaped, and everything else as it is.
     */
    fun StringBuilder.appendJson(value: String): StringBuilder {
        append('"')
        value.forEachIndexed { index, char ->
            when {
                char == '"' || char == '\\' -> append('\\').append(char)
                char == '\b' -> append("\\b")
                char == '\t' -> append("\\t")
                char == '\n' -> append("\\n")
                char == '\u000C' -> append("\\f")
                char == '\r' -> append("\\r")
                char < ' ' || isLoneSurrogate(value, index) -> append("\\u").append(char.code.toString(16).padStart(4, '0'))
                else -> append(char)
            }
        }
        return append('"')
    }

    private fun isLoneSurrogate(text: String, index: Int): Boolean = when {
        text[index].isHighSurrogate() -> text.getOrNull(index + 1)?.isLowSurrogate() != true
        text[index].isLowSurrogate() -> text.getOrNull(index - 1)?.isHighSurrogate() != true
        else -> false
    }

    private val threeDecimals = DateTimeFormatterBuilder().appendInstant(3).toFormatter()

    /** `Date.prototype.toISOString()`: UTC, cut to the millisecond, for example `2026-12-13T09:05:03.120Z`. */
    fun timestamp(time: Instant): String = threeDecimals.format(time.truncatedTo(ChronoUnit.MILLIS))
}
