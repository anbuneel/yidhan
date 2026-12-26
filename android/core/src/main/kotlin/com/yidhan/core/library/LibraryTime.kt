package com.yidhan.core.library

import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.time.format.FormatStyle
import java.util.Locale

/** Dates as the web's library shows them. */
object LibraryTime {
    /** Reads a Postgres timestamp as PostgREST sends it. Null when it does not parse. */
    fun parse(text: String?): Instant? = try {
        text?.let(OffsetDateTime::parse)?.toInstant()
    } catch (_: DateTimeParseException) {
        null
    }

    /**
     * `formatRelativeTime` in `src/utils/formatTime.ts`, with the iPhone's fix: at 28 and 29
     * days the web says "0 months ago". Past a year it is the short date in [locale].
     */
    fun relative(date: Instant, now: Instant, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String {
        val past = Duration.between(date, now)
        val days = past.toDays()
        fun ago(count: Long, unit: String) = "$count $unit${if (count == 1L) "" else "s"} ago"
        return when {
            past.toMinutes() < 1 -> "Just now"
            past.toHours() < 1 -> ago(past.toMinutes(), "minute")
            days < 1 -> ago(past.toHours(), "hour")
            days == 1L -> "Yesterday"
            days < 7 -> ago(days, "day")
            days < 30 -> ago(days / 7, "week")
            days < 360 -> ago(days / 30, "month")
            else -> DateTimeFormatter.ofLocalizedDate(FormatStyle.SHORT).withLocale(locale).format(date.atZone(zone))
        }
    }
}

/**
 * The library's chapters, as `groupNotesByChapter` in `src/utils/temporalGrouping.ts` with the
 * default arrangement: by last edit, newest first. Pinned notes come first, in their own.
 */
enum class LibraryChapter(val label: String) {
    PINNED("Pinned"),
    THIS_WEEK("This week"),
    LAST_WEEK("Last week"),
    THIS_MONTH("This month"),
    EARLIER("Earlier"),
    ARCHIVE("Archive");

    companion object {
        /**
         * `getChapterForDate`: from the start of the date's day to the start of today, in whole
         * days of 24 hours. Across a clock change that can be one day fewer, as on the web.
         */
        fun of(date: Instant, now: Instant, zone: ZoneId): LibraryChapter {
            fun startOfDay(time: Instant) = time.atZone(zone).toLocalDate().atStartOfDay(zone)
            val days = Duration.between(startOfDay(date), startOfDay(now)).toDays()
            return when {
                days < 8 -> THIS_WEEK
                days < 15 -> LAST_WEEK
                days < 31 -> THIS_MONTH
                days < 91 -> EARLIER
                else -> ARCHIVE
            }
        }

        /** Each chapter that has notes, in order. Every note is in exactly one. */
        fun group(notes: List<LibraryNote>, now: Instant, zone: ZoneId = ZoneId.systemDefault()): Map<LibraryChapter, List<LibraryNote>> =
            notes.sortedWith(LibraryNote.newestEditFirst)
                .groupBy { if (it.pinned) PINNED else of(it.editedAt ?: Instant.EPOCH, now, zone) }
                .toSortedMap()
    }
}
