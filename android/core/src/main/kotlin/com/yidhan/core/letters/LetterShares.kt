package com.yidhan.core.letters

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.library.MalformedRowException
import com.yidhan.core.settings.SettingChoice
import com.yidhan.core.vault.numberValue
import com.yidhan.core.vault.stringValue
import java.time.Duration
import java.time.Instant
import java.time.temporal.ChronoUnit
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

// A letter's row on the server (`LetterShares.swift`; `createNoteShare`, `revokeNoteShare` and
// `updateNoteShareExpiration` in `src/services/notes.ts`).
//
// - One row for each note, stopped and expired letters included. Sharing again writes over it, so
//   the old link stops working: the public finds a letter by its token.
// - The server caps the end at 30 days from its own clock.
// - The key is in no request, so nothing here has a place for it.

/** How long a letter lasts. There is no other value, so no other one can be sent. */
enum class LetterExpiry(val days: Int, override val label: String) : SettingChoice {
    ONE_DAY(1, "1 day"),
    SEVEN_DAYS(7, "7 days"),
    THIRTY_DAYS(30, "30 days");

    override val stored get() = days.toString()

    /** `computeExpiresAt`: whole days of 24 hours, by the phone's clock. */
    fun from(now: Instant): Instant = now.plus(Duration.ofDays(days.toLong())).truncatedTo(ChronoUnit.MILLIS)

    companion object {
        /** The web's default. */
        val STANDARD = SEVEN_DAYS

        /** The choice a live letter shows: the shortest that covers the days it has left (`ShareModal.tsx`). */
        fun covering(ends: Instant, now: Instant): LetterExpiry =
            entries.firstOrNull { ends <= now.plus(Duration.ofDays(it.days.toLong())) } ?: THIRTY_DAYS
    }
}

/** What the server has of a note's letter. */
sealed interface LetterState {
    /** The note was never shared. */
    data object None : LetterState

    /** The link opens until [ends]. */
    data class Live(val ends: Instant) : LetterState

    /** Sharing was stopped. */
    data object Stopped : LetterState

    /** The link worked until [ended], or null when that time does not read. */
    data class Expired(val ended: Instant?) : LetterState
}

/** A `note_shares` row, as its owner reads it. With the [token] anyone gets the ciphertext, so it is never printed. */
class LetterRow(
    val id: LowercaseUuid,
    val noteId: LowercaseUuid,
    val token: String,
    val encrypted: EncryptedLetter,
    private val expiresAt: String?,
    private val isStopped: Boolean,
) {
    fun state(now: Instant): LetterState {
        if (isStopped) return LetterState.Stopped
        val ends = LibraryTime.parse(expiresAt)
        return if (ends != null && ends > now) LetterState.Live(ends) else LetterState.Expired(ends)
    }

    /** Whether the link of [other] opens this letter too. The end may differ. */
    fun isSameLetter(other: LetterRow) = id == other.id && token == other.token && encrypted == other.encrypted

    /** Whether the server stored [write], and nothing came after it. */
    internal fun holds(write: LetterWrite) = token == write.token.value && encrypted == write.encrypted && !isStopped

    override fun toString() = "LetterRow"

    companion object {
        /** Throws [MalformedRowException] for a row that does not read. */
        fun read(row: JsonObject): LetterRow {
            fun text(column: String) = row[column].stringValue ?: throw MalformedRowException()
            fun id(column: String) = LowercaseUuid.parse(text(column)) ?: throw MalformedRowException()
            return LetterRow(
                id("id"), id("note_id"), text("share_token"),
                EncryptedLetter(text("encrypted_payload"), text("iv"), row["encryption_version"].numberValue?.toInt() ?: throw MalformedRowException()),
                expiresAt = row["expires_at"].stringValue,
                isStopped = (row["revoked_at"] ?: JsonNull) !is JsonNull,
            )
        }
    }
}

/** What a new letter writes to its row. The key is not here: it never leaves the phone but in the link. */
class LetterWrite(val token: LetterToken, val encrypted: EncryptedLetter, val expiresAt: Instant) {
    override fun toString() = "LetterWrite"
}

/** Why a request about a letter failed. It carries nothing of the letter, the link or the server's words. */
class LetterServerException(val failure: Failure) : Exception(failure.name) {
    enum class Failure {
        /** No answer came. A write may have been done. */
        NO_ANSWER,

        /** The answer does not read, or the server is in trouble. A write may have been done. */
        UNCLEAR,

        /** The sign-in is over, or is someone else's now. */
        SESSION_ENDED,

        /** The note has a row already (`23505`). */
        ALREADY_THERE,

        /** The row is not the one the write was for. */
        ROW_CHANGED,

        /** The end is more than 30 days off by the server's clock (`23514`). */
        TOO_LONG,

        /** The server said no. */
        REFUSED,
    }

    internal val mayHaveBeenDone get() = failure == Failure.NO_ANSWER || failure == Failure.UNCLEAR
}

/** The requests about one user's letters. Every one can throw [LetterServerException]. */
interface LetterServer {
    /** The note's row, a stopped or expired letter included. Null when it has none. */
    suspend fun letter(noteId: LowercaseUuid): LetterRow?

    suspend fun insert(noteId: LowercaseUuid, write: LetterWrite)

    /** Writes over [old] while the row still holds that letter. */
    suspend fun replace(old: LetterRow, write: LetterWrite)

    /** Stops [letter]. One that is stopped already keeps its time, and one that has taken its place is left alone. */
    suspend fun stop(letter: LetterRow, now: Instant)

    /** Sets the end of [letter] and nothing else, while it is live. Returns the row as stored. */
    suspend fun changeExpiry(letter: LetterRow, expiry: LetterExpiry, now: Instant): LetterRow
}

/** The note a letter is made from, as this device and the server both have it. */
class LetterSource(
    val title: String,
    /** The stored HTML. */
    val content: String,
    val tags: List<LetterTag>,
    val contentHash: String,
) {
    /** Never prints the note. */
    override fun toString() = "LetterSource"
}

/** Why no new letter can be made of a note now. */
enum class LetterRefusal(
    /** Not even the row may be read. The others still let the reader stop a letter that is out. */
    val blocksReading: Boolean = false,
) {
    /** The vault is locked, or the notes are not open. */
    CLOSED(blocksReading = true),
    OTHER_USER(blocksReading = true),

    /** The note is not here any more. */
    MISSING(blocksReading = true),

    /** A new note with no words in it, which is stored nowhere. */
    EMPTY(blocksReading = true),
    IN_TRASH,
    CONFLICT,

    /** It does not decrypt. */
    LOCKED,

    /** The note, or a tag on it, has changes that the server has not confirmed. */
    NOT_SYNCED,

    /** Words on screen are not stored. The letter would carry the ones before them. */
    UNSAVED_WORDS,

    /** Another device's version is stored, and the screen still shows the one before. */
    NOT_ON_SCREEN,

    /** This build is below `min_android_version`. Reading and stopping remain allowed. */
    CLIENT_OUTDATED,
}

sealed interface LetterSourceRead {
    class Ready(val source: LetterSource) : LetterSourceRead
    data class Refused(val refusal: LetterRefusal) : LetterSourceRead
}
