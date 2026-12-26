package com.yidhan.store

import app.cash.sqldelight.ColumnAdapter
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.store.db.NoteConflicts
import com.yidhan.store.db.NoteTags
import com.yidhan.store.db.Notes
import com.yidhan.store.db.SyncQueue
import com.yidhan.store.db.Tags
import com.yidhan.store.db.Waiting

typealias StoredNoteRow = Notes

typealias QueueEntry = SyncQueue

/** A queued change without its payload, as a send run plans with it. */
typealias WaitingEntry = Waiting

/** A value kept in a column as the web spells it. */
internal interface Stored {
    val stored: String
}

enum class SyncStatus(override val stored: String) : Stored {
    SYNCED("synced"),

    /** Changed here, and not sent yet. */
    PENDING("pending"),
    CONFLICT("conflict"),
}

enum class QueueOperation(override val stored: String) : Stored {
    CREATE("create"),
    UPDATE("update"),
    DELETE("delete"),
    SOFT_DELETE("soft_delete"),
    RESTORE("restore"),
    PIN("pin"),
    ADD_TAG("add_tag"),
    REMOVE_TAG("remove_tag"),
}

enum class QueueEntityType(override val stored: String) : Stored { NOTE("note"), TAG("tag"), NOTE_TAG("noteTag") }

enum class QueueStatus(override val stored: String) : Stored { PENDING("pending"), BLOCKED("blocked") }

internal inline fun <reified E> stored(): ColumnAdapter<E, String> where E : Enum<E>, E : Stored =
    object : ColumnAdapter<E, String> {
        private val values = enumValues<E>().associateBy { it.stored }
        override fun decode(databaseValue: String): E = values.getValue(databaseValue)
        override fun encode(value: E): String = value.stored
    }

/** What `NoteCipher.read` and `NoteForEditing.open` take. This table has no plaintext columns. */
val StoredNoteRow.fields: StoredNoteFields
    get() = StoredNoteFields(
        encryptedPayload = encryptedPayload,
        encryptionIv = encryptionIv,
        encryptionVersion = encryptionVersion.toInt(),
        contentHash = contentHash,
    )

typealias StoredTag = Tags

/** A note's link to a tag. */
typealias StoredTagLink = NoteTags

/** The server's version of a note in conflict. */
typealias StoredConflict = NoteConflicts
