package com.yidhan.store

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.FadedNoteRetention
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.store.NoteWrite
import com.yidhan.store.sync.ServerVersion
import com.yidhan.store.sync.hasNoOwnWords
import com.yidhan.store.sync.isInConflict
import com.yidhan.store.sync.isoTime
import com.yidhan.store.sync.markInConflict
import com.yidhan.store.sync.storedId
import com.yidhan.store.sync.write
import java.time.Instant

// What the app's screens read here, and the save of the open note (`SyncSessionStore.swift`).

/** The row in the server's form, so that the library reads a stored note by the same rules as a pulled one. */
private fun StoredNoteRow.asServerRow() = ServerNoteRow(
    id = storedId(id),
    userId = userId,
    fields = fields,
    pinned = pinned,
    deletedAt = deletedAt?.let(::isoTime),
    createdAt = isoTime(createdAt),
    updatedAt = serverUpdatedAtRaw ?: isoTime(serverUpdatedAt ?: updatedAt),
    displayUpdatedAt = isoTime(updatedAt),
)

private fun LocalNoteDatabase.withTags(notes: List<StoredNoteRow>, links: List<StoredTagLink>) =
    PulledRows(notes.map { it.asServerRow() }, tagRows(), links.map { ServerNoteTagRow(it.noteId, it.tagId) })

/** Every tag here. */
fun LocalNoteDatabase.tagRows(): List<ServerTagRow> = tags().map { ServerTagRow(it.id, it.name, it.color) }

// Neither of these is a transaction, and both read the notes one by one. A transaction, also one that
// only reads, holds up every save and every tap until it ends. A change in between is no harm: the
// library reads again after each one.

/** The notes on this device that are not in the trash, or [only] that one, with their tags. */
fun LocalNoteDatabase.libraryRows(only: LowercaseUuid? = null): PulledRows {
    val ids = if (only == null) tables.notesQueries.inLibrary().executeAsList().map(::storedId) else listOf(only)
    val links = if (only == null) tables.tagsQueries.allLinks().executeAsList() else tagLinks(only)
    return withTags(ids.mapNotNull(::note).filter { it.deletedAt == null }, links)
}

/** The notes in the trash that are still shown at [now], with their tags. */
fun LocalNoteDatabase.fadedRows(now: Instant): PulledRows {
    val ids = tables.notesQueries.faded(FadedNoteRetention.cutoff(now).toEpochMilli()).executeAsList().map(::storedId)
    return withTags(ids.mapNotNull(::note).filter { it.deletedAt != null }, tables.tagsQueries.allLinks().executeAsList())
}

/** How a note here stands to the version an open screen shows. */
sealed interface NoteStanding {
    /** That version. [isConfirmed]: the server has said that it holds these words, and nothing waits. */
    data class Current(val isConfirmed: Boolean) : NoteStanding

    /** Other words, which came from another device. */
    class Newer(val row: StoredNoteRow) : NoteStanding
    data object InConflict : NoteStanding
    data object InTrash : NoteStanding

    /** Another device deleted it. */
    data object Gone : NoteStanding
}

/** [basedOn] is the content hash of the version on screen. */
fun LocalNoteDatabase.standing(id: LowercaseUuid, basedOn: String?): NoteStanding {
    val row = note(id) ?: return NoteStanding.Gone
    return when {
        row.isInConflict -> NoteStanding.InConflict
        row.deletedAt != null -> NoteStanding.InTrash
        row.contentHash != basedOn -> NoteStanding.Newer(row)
        else -> NoteStanding.Current(isConfirmed = row.syncStatus == SyncStatus.SYNCED && row.hasNoOwnWords)
    }
}

/**
 * Saves the open note's words, which were written over the version whose hash is [basedOn], or over
 * none for a new note (`applyEditorSave`).
 *
 * A pull can put another device's version in the row while the words are being written. A plain
 * [LocalNoteDatabase.apply] would go over it, and the send too, for the row has the server's newest
 * time by then. So that version is kept beside these words, as a conflict. When another device
 * deleted the note, the row comes back with these words, in conflict with the deletion.
 */
fun LocalNoteDatabase.saveOver(write: NoteWrite, basedOn: String?): Unit = write {
    val row = note(write.noteId)
    val isGone = row == null && basedOn != null
    val theirs = row?.takeIf {
        !it.isInConflict && it.hasNoOwnWords && it.contentHash != basedOn && it.contentHash != write.encrypted.contentHash
    }
    put(write, mayInsert = write.isNew || isGone)
    if (theirs != null) tables.notesQueries.setUnseen(basedOn, write.noteId.value)
    if (isGone || theirs != null) markInConflict(write.noteId, theirs?.let { ServerVersion(it.asServerRow()) }, write.savedAt)
}
