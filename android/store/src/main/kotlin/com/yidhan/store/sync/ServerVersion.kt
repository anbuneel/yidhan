package com.yidhan.store.sync

import com.yidhan.core.crypto.EncryptedNote
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.library.TagRules
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.SyncStatus
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/** Another try cannot help: the change is blocked, with [message] as the reason. */
internal fun refuse(message: String): Nothing = throw SyncFailureException(SyncFailure(message))

/** The change waits, uses up a try and goes again (`RetryableSyncError`). */
internal fun retry(message: String): Nothing = throw SyncFailureException(SyncFailure(message, askedToRetry = true))

internal fun millis(text: String): Long = LibraryTime.parse(text)?.toEpochMilli() ?: refuse("Unreadable server timestamp")

private val ISO = DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

/** As JavaScript's `toISOString`. */
internal fun isoTime(millis: Long): String = ISO.format(Instant.ofEpochMilli(millis))

/** `updated_at`, or `created_at` from a server without the newer column. */
internal val ServerTagRow.serverTime: Long
    get() = millis(updatedAt ?: createdAt ?: refuse("Tag $id came back with no timestamp"))

/** The table holds only the web's colours. */
internal val ServerTagRow.knownColor: String
    get() = color?.takeIf { it in TagRules.COLORS } ?: TagRules.DEFAULT_COLOR

/**
 * A note's row on the server, checked. A row with text in a plaintext column, or without all of
 * its encryption fields, throws: it is never compared, stored or written over.
 */
internal class ServerVersion(private val row: ServerNoteRow) {
    val id get() = row.id

    val words: EncryptedNote = row.fields.run {
        val (payload, iv, hash) = listOf(encryptedPayload, encryptionIv, contentHash).map { it.orEmpty() }
        val version = encryptionVersion
        if (!title.isNullOrEmpty() || !content.isNullOrEmpty() || payload.isEmpty() || iv.isEmpty() || hash.isEmpty() || version == null) {
            refuse("Refusing to store plaintext server note ${row.id}")
        }
        EncryptedNote(payload, iv, hash, version)
    }

    /** As the server sent it. A write filters on this text: a parsed time drops Postgres's microseconds. */
    val updatedAt: String = row.updatedAt ?: refuse("Server note ${row.id} has no updated_at")
    val serverTime: Long = millis(updatedAt)
    val createdAt: Long = millis(row.createdAt ?: refuse("Server note $id has no created_at"))
    val pinned get() = row.pinned
    val deletedAt: Long? = row.deletedAt?.let(::millis)
    val displayUpdatedAt: Long = row.displayUpdatedAt?.let(::millis) ?: serverTime

    /** What another device can change without touching the words (`NOTE_METADATA_FIELDS`). [column] is its name in a write. */
    enum class Metadata(val column: String, private val value: (ServerNoteRow) -> Any?) {
        PINNED("pinned", ServerNoteRow::pinned),
        DELETED_AT("deleted_at", ServerNoteRow::deletedAt),
        DISPLAY_UPDATED_AT("display_updated_at", ServerNoteRow::displayUpdatedAt),
        ;

        fun differs(a: ServerVersion, b: ServerVersion) = value(a.row) != value(b.row)
    }

    val deletedAtText get() = row.deletedAt
    val displayUpdatedAtText get() = row.displayUpdatedAt

    /** Older than the version whose `updated_at` was [raw]. Compared in full: two versions can share a millisecond. */
    fun isOlderThan(raw: String?): Boolean {
        val other = LibraryTime.parse(raw) ?: return false
        return LibraryTime.parse(updatedAt)!! < other
    }

    fun hasMovedSince(local: StoredNoteRow): Boolean =
        local.serverUpdatedAtRaw?.let { it != updatedAt } ?: (serverTime > (local.lastSyncedAt ?: 0))

    /**
     * Whether it holds something this device has not seen: other words, or a trash under the
     * words written here (`holdsOtherWork`). The words are known when they are the ones here, the
     * ones the server last confirmed, or the ones last sent, whose answer may have been lost.
     */
    fun holdsOtherWork(local: StoredNoteRow): Boolean {
        val hash = words.contentHash
        if (hash == local.contentHash) return false
        val isKnown = hash == local.confirmedContentHash || hash == local.sentContentHash
        return !isKnown || (deletedAt != null && local.deletedAt == null)
    }
}

/** Every word here is one the server has confirmed (`hasNoOwnWords`). */
internal val StoredNoteRow.hasNoOwnWords get() = contentHash == confirmedContentHash

internal val StoredNoteRow.isInConflict get() = syncStatus == SyncStatus.CONFLICT
