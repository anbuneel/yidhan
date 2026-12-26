package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.sync.SyncFailure
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.QueueEntityType
import com.yidhan.store.QueueEntry
import com.yidhan.store.QueueOperation
import com.yidhan.store.QueueStatus
import com.yidhan.store.WaitingEntry
import java.util.UUID
import kotlinx.serialization.json.JsonObject

// The sync queue (`src/services/offlineNotes.ts`, `processQueuedEntryAndPersist` in
// `syncEngine.ts`, and `SyncQueue.swift`). Every write here starts with checkWritable and is one
// short transaction, because the editor saves on the main thread.

internal const val MAX_SYNC_RETRIES = 5
internal const val STALE_AFTER_MILLIS = 24 * 60 * 60 * 1000L
internal const val STALE_MIN_RETRIES = 3L
internal const val STALE_MESSAGE = "Change has been pending for over 24 hours and now needs manual retry."

/** What a queued change is about, and which changes it can have. */
internal sealed class QueuedEntity(val type: QueueEntityType, val id: String, val operations: Set<QueueOperation>) {
    class Note(id: LowercaseUuid) : QueuedEntity(QueueEntityType.NOTE, id.value, QueueOperation.entries.toSet() - LINK_OPERATIONS)

    class Tag(id: LowercaseUuid) :
        QueuedEntity(QueueEntityType.TAG, id.value, setOf(QueueOperation.CREATE, QueueOperation.UPDATE, QueueOperation.DELETE))

    /** A note's link to a tag. Its id is `<noteId>:<tagId>`, as on the web. */
    class NoteTag(noteId: LowercaseUuid, tagId: LowercaseUuid) : QueuedEntity(QueueEntityType.NOTE_TAG, "$noteId:$tagId", LINK_OPERATIONS)

    private companion object {
        val LINK_OPERATIONS = setOf(QueueOperation.ADD_TAG, QueueOperation.REMOVE_TAG)
    }
}

/**
 * Queues a change, in place of the ones it makes pointless (`queueSyncOperation`). Call it in the
 * transaction that changes the row. [payload] is in the server's column names, as the web's is.
 */
internal fun LocalNoteDatabase.enqueue(operation: QueueOperation, entity: QueuedEntity, payload: JsonObject, now: Long) {
    checkWritable(userId)
    require(operation in entity.operations) { "$operation on a ${entity.type}" }
    tables.transaction {
        tables.syncQueueQueries.deleteReplaced(entity.type, entity.id, replacedBy(operation))
        // JsonObject writes no spaces, which the table's check on a note's payload needs.
        tables.syncQueueQueries.add(UUID.randomUUID().toString(), operation, entity.type, entity.id, payload.toString(), now)
    }
}

/**
 * `compactQueueForEntity`. Blocked changes go too: Retry would send them after the newer one and
 * undo it. A create never goes, because it can be the only copy of the note.
 */
private fun replacedBy(operation: QueueOperation): Set<QueueOperation> = when (operation) {
    QueueOperation.CREATE -> emptySet()
    QueueOperation.UPDATE, QueueOperation.PIN -> setOf(operation)
    QueueOperation.DELETE -> QueueOperation.entries.toSet() - QueueOperation.CREATE
    QueueOperation.SOFT_DELETE, QueueOperation.RESTORE -> setOf(QueueOperation.SOFT_DELETE, QueueOperation.RESTORE)
    QueueOperation.ADD_TAG, QueueOperation.REMOVE_TAG -> setOf(QueueOperation.ADD_TAG, QueueOperation.REMOVE_TAG)
}

/** The changes to send, in the order to send them (`getPendingSyncQueue`). */
internal fun LocalNoteDatabase.waitingEntries(): List<WaitingEntry> = tables.syncQueueQueries.waiting().executeAsList()

/** A change as it is now, or null when it has been sent, blocked or replaced. */
internal fun LocalNoteDatabase.waitingEntry(id: Long): QueueEntry? = tables.syncQueueQueries.waitingById(id).executeAsOneOrNull()

data class QueueCounts(
    val pending: Long,
    val blocked: Long,
    /** Why the last of them was blocked. Never shown as it is (`BlockedReason`). */
    val blockedError: String? = null,
)

/** `getSyncQueueSnapshot`. The main thread asks, so it is no transaction, which would wait for one that is open. */
fun LocalNoteDatabase.queueCounts(): QueueCounts {
    fun count(status: QueueStatus) = tables.syncQueueQueries.countByStatus(status).executeAsOne()
    return QueueCounts(count(QueueStatus.PENDING), count(QueueStatus.BLOCKED), tables.syncQueueQueries.lastBlockedError().executeAsOneOrNull()?.lastError)
}

/** What the server does not have, for the question before a sign-out (`UnsentWorkCount.swift`). */
class Unsent(
    /** Each with a change that waits or is blocked, its own or to its tags, or in conflict. */
    val notes: Set<LowercaseUuid>,
    val hasTagChanges: Boolean,
    /** Some of it is blocked: no connection sends that by itself. */
    val hasBlocked: Boolean,
)

/** Reads ids only. */
fun LocalNoteDatabase.unsent(): Unsent = tables.transactionWithResult {
    fun queued(type: QueueEntityType) = tables.syncQueueQueries.queuedIds(type).executeAsList()
    val notes = queued(QueueEntityType.NOTE) + queued(QueueEntityType.NOTE_TAG).map { it.substringBefore(':') } +
        tables.notesQueries.unsyncedIds().executeAsList()
    Unsent(notes.mapTo(mutableSetOf(), ::storedId), queued(QueueEntityType.TAG).isNotEmpty(), queueCounts().blocked > 0)
}

/**
 * Blocks each change made over 24 hours ago that has failed 3 times or more, so it shows as stuck
 * and not as waiting. Never a create. Returns how many.
 */
internal fun LocalNoteDatabase.blockStaleEntries(now: Long): Int {
    checkWritable(userId)
    return tables.syncQueueQueries.blockStale(STALE_MESSAGE, now, now - STALE_AFTER_MILLIS, STALE_MIN_RETRIES).value.toInt()
}

/**
 * "Retry blocked changes": each goes back to waiting with no tries used, except the ones this
 * device has since undone, which go (`retryBlockedSyncEntries`). Returns how many were blocked.
 *
 * Between two runs only ([SyncEngine.retryBlocked]).
 */
internal fun LocalNoteDatabase.retryBlockedEntries(now: Long): Int {
    checkWritable(userId)
    return tables.transactionWithResult {
        (tables.syncQueueQueries.deleteUndone().value + tables.syncQueueQueries.retryBlocked(now).value).toInt()
    }
}

/** What became of one entry in a send run. */
internal sealed interface Recorded {
    data object Sent : Recorded

    data object InConflict : Recorded

    /** Waiting still, after [retryCount] tries that count. */
    data class WillRetry(val retryCount: Int) : Recorded

    data object Blocked : Recorded
}

/** Writes down what a send came to, in one transaction (`processQueuedEntryAndPersist`). */
internal fun LocalNoteDatabase.record(outcome: SendOutcome, entry: QueueEntry, now: Long): Recorded = when (outcome) {
    SendOutcome.Processed -> Recorded.Sent.also { finish(entry, now) }
    // Both versions are kept elsewhere, and the reader's choice queues a new entry.
    SendOutcome.Conflict -> Recorded.InConflict.also { finish(entry, now = null) }
    is SendOutcome.Failed ->
        if (outcome.failure.code == DUPLICATE_KEY && entry.operation == QueueOperation.ADD_TAG) {
            // The server has the link already.
            Recorded.Sent.also { finish(entry, now) }
        } else {
            recordFailure(outcome.failure, entry, now)
        }
}

internal const val DUPLICATE_KEY = "23505"

/** Takes the entry off the queue. [now] is null when the server did not take the change. */
private fun LocalNoteDatabase.finish(entry: QueueEntry, now: Long?) {
    checkWritable(userId)
    tables.transaction {
        tables.syncQueueQueries.remove(entry.id)
        // `markNoteTagSynced`: from here, a pull may drop the link. Not while a newer change to it waits.
        if (now != null && entry.operation == QueueOperation.ADD_TAG &&
            !tables.syncQueueQueries.isQueued(entry.entityType, entry.entityId).executeAsOne()
        ) {
            val (noteId, tagId) = entry.entityId.split(":")
            tables.tagsQueries.markLinkSynced(now, noteId, tagId)
        }
    }
}

/** Counts a try and blocks the entry when it cannot be sent, or not again. */
internal fun LocalNoteDatabase.recordFailure(failure: SyncFailure, entry: QueueEntry, now: Long): Recorded {
    checkWritable(userId)
    val retryCount = entry.retryCount.toInt() + if (failure.noAnswer) 0 else 1
    val again = failure.isRetryable && retryCount < MAX_SYNC_RETRIES
    tables.syncQueueQueries.recordFailure(
        status = if (again) QueueStatus.PENDING else QueueStatus.BLOCKED,
        retryCount = retryCount.toLong(),
        lastError = failure.lastError,
        now = now,
        blockedAt = if (again) null else now,
        id = entry.id,
    )
    return if (again) Recorded.WillRetry(retryCount) else Recorded.Blocked
}
