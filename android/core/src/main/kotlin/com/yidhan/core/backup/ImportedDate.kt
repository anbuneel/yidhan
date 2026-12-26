package com.yidhan.core.backup

import java.time.DateTimeException
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * `new Date(text)` for the form ECMAScript describes (`JSDateParser` in `BackupRestorePlan.swift`):
 * a year, a month or a day, then maybe a time, then maybe `Z` or an offset. A day alone is UTC. A
 * time with no offset is local time. Every date the web writes has this form. Other forms that a
 * browser guesses at, such as `March 7, 2026`, give null.
 */
internal object ImportedDate {
    private val form = Regex(
        """([0-9]{4}|[+-][0-9]{6})(?:-([0-9]{2})(?:-([0-9]{2}))?)?""" +
            """(?:T([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]+))?)?)?(Z|[+-][0-9]{2}:[0-9]{2})?""",
    )

    /** ECMAScript's last time value, on either side of 1970. */
    private const val LAST_MILLIS = 8_640_000_000_000_000

    fun parse(text: String, zone: ZoneId = ZoneId.systemDefault()): Instant? {
        val (year, month, day, hour, minute, second, fraction, offset) = form.matchEntire(text)?.destructured ?: return null
        // An offset is for a time. Midnight at the end of a day is written 24:00.
        if (year == "-000000" || (hour.isEmpty() && offset.length > 1)) return null
        val isEndOfDay = hour == "24"
        val millis = fraction.padEnd(3, '0').take(3).toInt()
        if (isEndOfDay && (minute.toInt() != 0 || second.orZero() != 0 || millis != 0)) return null
        return try {
            val time = LocalDateTime.of(
                year.toInt(), month.ifEmpty { "1" }.toInt(), day.ifEmpty { "1" }.toInt(),
                if (isEndOfDay) 0 else hour.orZero(), minute.orZero(), second.orZero(), millis * 1_000_000,
            ).plusDays(if (isEndOfDay) 1 else 0)
            val instant = when {
                offset.length > 1 -> time.toInstant(ZoneOffset.UTC).minusSeconds(seconds(offset) ?: return null)
                offset == "Z" || hour.isEmpty() -> time.toInstant(ZoneOffset.UTC)
                else -> time.atZone(zone).toInstant()
            }
            instant.takeIf { it.toEpochMilli() in -LAST_MILLIS..LAST_MILLIS }
        } catch (_: DateTimeException) {
            null
        }
    }

    private fun String.orZero() = ifEmpty { "0" }.toInt()

    /** Not `ZoneOffset`, which ends at 18 hours. JavaScript goes to 23:59. */
    private fun seconds(offset: String): Long? {
        val (hours, minutes) = offset.drop(1).split(':').map { it.toLong() }
        if (hours > 23 || minutes > 59) return null
        return (hours * 60 + minutes) * if (offset[0] == '-') -60 else 60
    }
}
