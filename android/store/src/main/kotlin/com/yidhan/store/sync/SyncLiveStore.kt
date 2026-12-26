package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.QueueEntityType
import com.yidhan.store.SyncStatus

// What a change that comes live writes on this device (`upsertNoteFromServer`,
// `recordRefusedSoftDelete`, `deleteNoteFromServer`, `upsertTagFromServer`, `deleteTagFromServer`,
// `SyncRealtimeStore.swift`). Nothing here queues a change, so the echo of this device's own cannot
// loop. Nothing here moves a pull cursor: a stream can miss a change, and the next pull must still
// read it. Each returns whether something here changed.

/**
 * The server's row, unless something here is newer.
 *
 * - Over unsent words it is never stored, however new: their send finds the conflict. Only a note
 *   another device faded under them is one now, so that it is not hidden here.
 * - A note in conflict stays as it is, and the version kept beside it becomes this one.
 * - A pin, trash or restore that waits here stays, and the rest of the row is taken. The web
 *   compares clocks to tell whether the row is newer than such a change. The iPhone and a pull
 *   leave the note alone.
 */
internal fun LocalNoteDatabase.takeLiveNote(server: ServerVersion, now: Long): Boolean = write {
    val local = note(server.id)
    val waiting = queuedOperations(server.id)
    when {
        local == null -> {
            // Deleted here for good, and the server has still to hear of it.
            val isWanted = waiting.isEmpty()
            if (isWanted) putNote(server)
            isWanted
        }
        local.isInConflict -> markInConflict(server.id, server, now)
        // The echo of this device's own change, or a row that waited behind a pull. The date the
        // server gave an edit from here comes with the next pull, as on the iPhone.
        server.updatedAt == local.serverUpdatedAtRaw || server.isOlderThan(local.serverUpdatedAtRaw) -> false
        local.hasUnsentWords(waiting) -> {
            val isFadedUnderThem = server.deletedAt != null && local.deletedAt == null && waiting.none { it in TRASH_OPERATIONS }
            isFadedUnderThem && markInConflict(server.id, server, now)
        }
        else -> {
            storeRow(local, server, waiting)
            true
        }
    }
}

/** Another device deleted the note for good. Over anything unsent that is a conflict. */
internal fun LocalNoteDatabase.takeLiveDelete(noteId: LowercaseUuid, now: Long): Boolean = write {
    val local = note(noteId) ?: return@write false
    if (local.syncStatus != SyncStatus.SYNCED || queuedOperations(noteId).isNotEmpty()) return@write markInConflict(noteId, null, now)
    removeNoteHere(noteId)
    true
}

private fun LocalNoteDatabase.isTagBusy(tagId: LowercaseUuid) =
    tag(tagId)?.let { it.syncStatus != SyncStatus.SYNCED } == true ||
        tables.syncQueueQueries.isQueued(QueueEntityType.TAG, tagId.value).executeAsOne()

/** The last one to write a tag wins, so one with a change waiting here is left alone. */
internal fun LocalNoteDatabase.takeLiveTag(server: PulledTag): Boolean = write {
    val local = tag(server.id)
    val isOld = (local?.serverUpdatedAt ?: Long.MIN_VALUE) > server.serverTime
    !isOld && !isTagBusy(server.id) && putTag(server, local)
}

/** The web deletes the tag even when a rename of it waits. That send finds it gone (`updateTag`). */
internal fun LocalNoteDatabase.takeLiveTagDelete(tagId: LowercaseUuid): Boolean = write {
    if (tag(tagId) == null || isTagBusy(tagId)) return@write false
    removeTagHere(tagId)
    true
}

/** [onServer] is every link the server has for the note, each as `<noteId>:<tagId>`. */
internal fun LocalNoteDatabase.takeLiveLinks(noteId: LowercaseUuid, onServer: Set<String>, now: Long): Boolean = write {
    takeLinks(onServer, mayRemove = true, now, only = noteId) != (0 to 0)
}
