package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.library.ServerTagRow
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.QueueEntityType
import com.yidhan.store.QueueEntry
import com.yidhan.store.QueueOperation
import com.yidhan.store.QueueStatus
import com.yidhan.store.StoredConflict
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.SyncStatus
import com.yidhan.store.sync.ServerVersion.Metadata
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

// What a send writes on this device (`syncEngine.ts`, `noteConflicts.ts`, `SyncWriteStore.swift`).
// Each function starts with checkWritable and is one transaction, so a crash leaves all of it or
// none. The entry being sent is still in the queue when these run.

internal fun <R> LocalNoteDatabase.write(body: () -> R): R {
    checkWritable(userId)
    return tables.transactionWithResult { body() }
}

private fun LocalNoteDatabase.otherOperations(entry: QueueEntry): List<QueueOperation> =
    tables.syncQueueQueries.otherOperations(entry.entityType, entry.entityId, entry.id).executeAsList()

/** Every change of the note that waits, blocked ones too. */
internal fun LocalNoteDatabase.queuedOperations(noteId: LowercaseUuid): List<QueueOperation> =
    tables.syncQueueQueries.otherOperations(QueueEntityType.NOTE, noteId.value, exceptId = 0).executeAsList()

/** Before the request: its answer can be lost after the write has landed. */
internal fun LocalNoteDatabase.markSent(noteId: LowercaseUuid, words: String): Unit = write {
    tables.notesQueries.setSent(words, noteId.value)
}

/**
 * The server has this device's words (`markNoteSynced`). That ends a conflict. The note is synced
 * unless it was edited while the write was on its way.
 */
internal fun LocalNoteDatabase.markNoteSynced(noteId: LowercaseUuid, server: ServerVersion): Unit = write {
    tables.notesQueries.setConfirmed(server.words.contentHash, server.serverTime, server.updatedAt, noteId.value)
    tables.syncQueries.removeConflict(noteId.value)
}

/**
 * [markNoteSynced] after an update, with the metadata another device changed (`adoptServerMetadata`).
 * A pull might never bring it. Not while another change to the note waits here: that one is newer.
 */
internal fun LocalNoteDatabase.markUpdated(noteId: LowercaseUuid, entry: QueueEntry, server: ServerVersion, changedThere: Set<Metadata>): Unit = write {
    val local = note(noteId)
    if (local != null && changedThere.isNotEmpty() && otherOperations(entry).isEmpty()) {
        tables.notesQueries.setMetadata(
            pinned = if (Metadata.PINNED in changedThere) server.pinned else local.pinned,
            deletedAt = if (Metadata.DELETED_AT in changedThere) server.deletedAt else local.deletedAt,
            updatedAt = if (Metadata.DISPLAY_UPDATED_AT in changedThere) server.displayUpdatedAt else local.updatedAt,
            id = noteId.value,
        )
    }
    markNoteSynced(noteId, server)
}

/**
 * Whether this device holds words of the note that the server has not confirmed. A waiting pin,
 * trash or restore carries none.
 */
internal fun StoredNoteRow.hasUnsentWords(waiting: List<QueueOperation>) = isInConflict ||
    QueueOperation.CREATE in waiting || QueueOperation.UPDATE in waiting ||
    (syncStatus == SyncStatus.PENDING && !hasNoOwnWords)

/**
 * Stores the whole row a pin, trash or restore got back (`takeServerRow`). It can hold words
 * another device wrote. The time alone would hide them: the pull asks for newer rows, and the
 * next edit here would replace them with no conflict.
 *
 * - A note in conflict stays in conflict, and its kept version becomes this one.
 * - Over unsent words nothing is stored, not even the time. Their own send finds the conflict.
 * - A pin, trash or restore that still waits is newer than the row's.
 */
internal fun LocalNoteDatabase.takeServerRow(noteId: LowercaseUuid, entry: QueueEntry, server: ServerVersion, now: Long): Unit = write {
    val local = note(noteId) ?: return@write
    if (local.isInConflict) {
        markInConflict(noteId, server, now)
        return@write
    }
    val waiting = otherOperations(entry)
    if (!local.hasUnsentWords(waiting)) storeRow(local, server, waiting)
}

/** The server's row over the note, but for the pin, trash or restore that is [waiting] here. */
internal fun LocalNoteDatabase.storeRow(local: StoredNoteRow, server: ServerVersion, waiting: List<QueueOperation>) {
    tables.notesQueries.setServerWords(
        encryptedPayload = server.words.ciphertext,
        encryptionIv = server.words.iv,
        encryptionVersion = server.words.version.toLong(),
        contentHash = server.words.contentHash,
        serverTime = server.serverTime,
        serverTimeRaw = server.updatedAt,
        syncStatus = if (waiting.isEmpty()) SyncStatus.SYNCED else SyncStatus.PENDING,
        id = local.id,
    )
    tables.notesQueries.setMetadata(
        pinned = if (QueueOperation.PIN in waiting) local.pinned else server.pinned,
        deletedAt = if (waiting.any { it in TRASH_OPERATIONS }) local.deletedAt else server.deletedAt,
        updatedAt = if (waiting.isEmpty()) server.displayUpdatedAt else local.updatedAt,
        id = local.id,
    )
}

internal val TRASH_OPERATIONS = setOf(QueueOperation.SOFT_DELETE, QueueOperation.RESTORE)

/**
 * Puts the note in conflict and keeps the server's version beside it, or that another device
 * deleted it when [server] is null (`markNoteInConflict`). This device's words stay as they are.
 *
 * One that is in conflict already keeps its date and the reader's "Not now", and its kept version
 * only ever becomes a newer one. False when nothing changed.
 */
internal fun LocalNoteDatabase.markInConflict(noteId: LowercaseUuid, server: ServerVersion?, now: Long): Boolean = write {
    val local = note(noteId) ?: return@write false
    // A version left by a conflict that has ended says nothing about this one.
    val kept = if (local.isInConflict) conflict(noteId) else null
    if (kept != null && server.isNothingNew(kept)) return@write false
    tables.notesQueries.setInConflict(noteId.value)
    putConflict(noteId, server, kept?.detectedAt ?: now, kept?.dismissed ?: false)
    true
}

private fun ServerVersion?.isNothingNew(kept: StoredConflict) =
    if (this == null) kept.serverDeleted else updatedAt == kept.serverUpdatedAtRaw || isOlderThan(kept.serverUpdatedAtRaw)

private fun LocalNoteDatabase.putConflict(noteId: LowercaseUuid, server: ServerVersion?, detectedAt: Long, dismissed: Boolean) {
    if (server == null) {
        tables.syncQueries.putDeletedOnServer(noteId.value, detectedAt, dismissed)
        return
    }
    tables.syncQueries.putServerVersion(
        noteId = noteId.value,
        serverUpdatedAtRaw = server.updatedAt,
        serverPinned = server.pinned,
        serverDeletedAt = server.deletedAtText,
        serverDisplayUpdatedAt = server.displayUpdatedAtText,
        serverEncryptedPayload = server.words.ciphertext,
        serverEncryptionIv = server.words.iv,
        serverEncryptionVersion = server.words.version.toLong(),
        serverContentHash = server.words.contentHash,
        detectedAt = detectedAt,
        dismissed = dismissed,
    )
}

/** Queues a note's link to a tag. */
internal fun LocalNoteDatabase.enqueueLink(operation: QueueOperation, noteId: LowercaseUuid, tagId: LowercaseUuid, now: Long) =
    enqueue(operation, QueuedEntity.NoteTag(noteId, tagId), buildJsonObject { put("noteId", noteId.value); put("tagId", tagId.value) }, now)

internal fun storedId(stored: String) = checkNotNull(LowercaseUuid.parse(stored))

/**
 * Queues the note's tag links again before the server's lost row is rebuilt (`requeueNoteTagLinks`):
 * they went with the row. Before, because once the row is there nothing rebuilds it again, and
 * the insert's answer can be lost.
 */
internal fun LocalNoteDatabase.requeueLinks(noteId: LowercaseUuid, now: Long): Unit = write {
    tables.tagsQueries.setLinksPending(noteId.value)
    for (link in tagLinks(noteId)) enqueueLink(QueueOperation.ADD_TAG, noteId, storedId(link.tagId), now)
}

/** The rebuilt row is there, so a create that still waits, or is blocked, has nothing left to do (`settleRebuiltNote`). */
internal fun LocalNoteDatabase.markRebuilt(noteId: LowercaseUuid, server: ServerVersion): Unit = write {
    tables.syncQueueQueries.deleteReplaced(QueueEntityType.NOTE, noteId.value, setOf(QueueOperation.CREATE))
    markNoteSynced(noteId, server)
}

/** The note, its tag links, its conflict and all that is queued for them. */
internal fun LocalNoteDatabase.removeNoteHere(noteId: LowercaseUuid): Unit = write {
    tables.notesQueries.delete(noteId.value)
    tables.syncQueries.removeConflict(noteId.value)
    tables.tagsQueries.removeLinksOfNote(noteId.value)
    tables.syncQueueQueries.removeForNote(noteId.value)
}

// Tags

/** `markTagSynced`. A rename that still waits keeps the tag pending. */
internal fun LocalNoteDatabase.markTagSynced(tagId: LowercaseUuid, entry: QueueEntry, server: ServerTagRow): Unit = write {
    val status = if (otherOperations(entry).isEmpty()) SyncStatus.SYNCED else SyncStatus.PENDING
    tables.tagsQueries.setTagSynced(status, server.serverTime, tagId.value)
}

/** The tag, its links and all that is queued for them. The web leaves the links behind when the server has lost the tag. */
internal fun LocalNoteDatabase.removeTagHere(tagId: LowercaseUuid): Unit = write {
    tables.tagsQueries.deleteTag(tagId.value)
    tables.tagsQueries.removeLinksOfTag(tagId.value)
    tables.syncQueueQueries.removeForTag(tagId.value)
}

/** How a rename or a delete of the tag waits here, or null when none does. */
internal fun LocalNoteDatabase.waitingNameChange(tagId: LowercaseUuid): QueueStatus? {
    val statuses = tables.syncQueueQueries.tagNameChanges(tagId.value).executeAsList()
    return QueueStatus.PENDING.takeIf { it in statuses } ?: statuses.firstOrNull()
}

/**
 * Another device made a tag with this name first. Its tag stays, the notes tagged here move to
 * it, and this device's own, which the server never had, goes (`client-contract.md`, "Writes").
 */
internal fun LocalNoteDatabase.adoptTag(ownId: LowercaseUuid, server: ServerTagRow, now: Long): Unit = write {
    val serverId = LowercaseUuid.parse(server.id) ?: refuse("Server tag id is not a UUID")
    if (tag(ownId)?.name != server.name) retry("Tag $ownId was renamed while it was being created")
    tables.tagsQueries.insertServerTag(
        id = serverId.value,
        userId = userId.value,
        name = server.name,
        color = server.knownColor,
        createdAt = LibraryTime.parse(server.createdAt)?.toEpochMilli() ?: now,
        serverTime = server.serverTime,
        now = now,
    )
    val notes = tables.tagsQueries.linksOfTag(ownId.value).executeAsList().map { storedId(it.noteId) }
    removeTagHere(ownId)
    for (noteId in notes) {
        tables.tagsQueries.addLink(noteId.value, serverId.value)
        enqueueLink(QueueOperation.ADD_TAG, noteId, serverId, now)
    }
}
