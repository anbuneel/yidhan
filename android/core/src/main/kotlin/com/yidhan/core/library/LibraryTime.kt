package com.yidhan.core.library

import java.time.Duration
import java.time.Instant
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeParseException
import java.time.format.FormatStyle
import java.time.format.TextStyle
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
 * The library's chapters, as `src/utils/temporalGrouping.ts` with the default arrangement:
 * Pinned, This week, each month of this year, then each past year, by last edit, newest first.
 */
data class LibraryChapter(
    /** The web's `ChapterKey`: "pinned", "thisWeek", "2027-03" or "2026". */
    val key: String,
    val label: String,
) {
    /** A month or a year: everything after Pinned and This week. It folds to one line. */
    val isOlder get() = this != PINNED && this != THIS_WEEK

    companion object {
        val PINNED = LibraryChapter("pinned", "Pinned")
        val THIS_WEEK = LibraryChapter("thisWeek", "This week")

        /** A library this small starts with every chapter open. */
        private const val SMALL_LIBRARY = 20

        /**
         * `getChapterForDate`: This week for today and the seven days before it, then the month
         * while it is in this year, then the year. The days are whole days of 24 hours from the
         * start of the date's day to the start of today. Across a clock change that can be one
         * day fewer, as on the web.
         */
        fun of(date: Instant, now: Instant, zone: ZoneId): LibraryChapter {
            val day = date.atZone(zone).toLocalDate()
            val today = now.atZone(zone).toLocalDate()
            return when {
                Duration.between(day.atStartOfDay(zone), today.atStartOfDay(zone)).toDays() < 8 -> THIS_WEEK
                day.year < today.year -> LibraryChapter("${day.year}", "${day.year}")
                // English, as the rest of the app is.
                else -> LibraryChapter(
                    "${day.year}-${day.monthValue.toString().padStart(2, '0')}",
                    day.month.getDisplayName(TextStyle.FULL, Locale.ENGLISH),
                )
            }
        }

        /** Each chapter that has notes, in order. Every note is in exactly one. */
        fun group(notes: List<LibraryNote>, now: Instant, zone: ZoneId = ZoneId.systemDefault()): Map<LibraryChapter, List<LibraryNote>> {
            val chapters = notes.sortedWith(LibraryNote.newestEditFirst)
                .groupBy { if (it.pinned) PINNED else of(it.editedAt ?: Instant.EPOCH, now, zone) }
            // "2027-03" sorts after "2027-02" and after "2026", so newest first is reverse order.
            val order = listOf(PINNED, THIS_WEEK) + chapters.keys.filter { it.isOlder }.sortedByDescending { it.key }
            return order.filter { it in chapters }.associateWith { chapters.getValue(it) }
        }

        /**
         * `startsOpen`: Pinned and This week always do. Months and years start folded from 20
         * notes, except that the newest starts open when nothing is over it, so the page never
         * starts with no notes on it.
         */
        fun startsOpen(chapter: LibraryChapter, first: LibraryChapter?, noteCount: Int): Boolean =
            !chapter.isOlder || noteCount < SMALL_LIBRARY || chapter == first
    }
}
