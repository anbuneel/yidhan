package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.QueueEntityType
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.StoredTag
import com.yidhan.store.SyncStatus

// What a pull writes on this device (`doPullRemoteChanges`, `reconcileNoteTags`,
// `SyncPullStore.swift`). Nothing here queues a change.

private const val NOTES = "notes"
private const val TAGS = "tags"

/**
 * The time to ask for newer notes from, or null for all of them. It is the newest `updated_at`
 * a finished pull has read, so a send never moves it past another device's change. The web keeps the
 * same mark (`src/services/pullMarks.ts`).
 */
internal fun LocalNoteDatabase.notesCursor(): Long? =
    if (tables.notesQueries.hasUnconfirmed().executeAsOne()) null else cursor(NOTES)

internal fun LocalNoteDatabase.tagsCursor(): Long? = cursor(TAGS)

private fun LocalNoteDatabase.cursor(table: String): Long? = tables.syncQueries.pullCursor(table).executeAsOneOrNull()

/**
 * Moves a cursor to the [newest] row read, but not past the [oldestLeft]. A row left alone, because
 * something here waits, may never change on the server again. It is read again until it is taken.
 */
private fun LocalNoteDatabase.moveCursor(table: String, newest: Long?, oldestLeft: Long?) {
    val next = listOfNotNull(maxOf(newest ?: return, cursor(table) ?: 0), oldestLeft?.minus(1)).min()
    tables.syncQueries.setPullCursor(table, next)
}

/** `OFFLINE_CACHE_SCHEMA_VERSION`. Raise it when a build needs rows that earlier ones did not store: every device then reads them all again. */
internal const val STORED_ROWS_VERSION = 1L

/**
 * Whether this device has once had every note (`needsHydration`, the other way round). Until then a
 * pull reads everything, and an empty library may only mean that the notes are not here yet.
 */
fun LocalNoteDatabase.hasWholeLibrary(): Boolean = tables.syncQueries.hasWholeLibrary(STORED_ROWS_VERSION).executeAsOne()

private fun LocalNoteDatabase.queued(type: QueueEntityType): Set<String> = tables.syncQueueQueries.queuedIds(type).executeAsList().toSet()

/**
 * The server sent a row that is unsafe, and no pull has ended well since. What is here is then not
 * shown. The next pull reads the whole library again.
 */
fun LocalNoteDatabase.isRefused(): Boolean = tables.syncQueries.isRefused().executeAsOne()

internal fun LocalNoteDatabase.setRefused(now: Long) {
    write { tables.syncQueries.setRefused(STORED_ROWS_VERSION, now) }
}

/**
 * How long a pull keeps other writes out. A save and a tap on a pin, on the main thread, wait for
 * whatever transaction is open. Reads do not (`LocalNoteDatabase.Callback`).
 */
internal const val PULL_STEP_NANOS = 8_000_000L

/**
 * [body] for each of [items], in transactions of about [LocalNoteDatabase.pullStepNanos]. The reader
 * can change anything between two of them, so [read] what waits here again in each one.
 */
private fun <T, W> LocalNoteDatabase.inSteps(items: Collection<T>, read: () -> W, body: (T, W) -> Unit) {
    val left = items.iterator()
    while (left.hasNext()) {
        write {
            val start = System.nanoTime()
            val waiting = read()
            do body(left.next(), waiting) while (left.hasNext() && System.nanoTime() - start < pullStepNanos)
        }
        betweenSteps()
    }
}

/**
 * Stores one pull, in steps: its rows are all checked by now, and what may be deleted is settled.
 * What waits here is read in each step, so a change made while the pull was on the network, or
 * between two steps, is seen and kept.
 *
 * The cursors move after the rows they are about, and the library is whole only at the end. When the
 * app is ended in between, the next pull reads the same rows again.
 */
internal fun LocalNoteDatabase.applyPull(pulled: PulledRows, now: Long): PullResult {
    val pulledNotes = pulled.notes?.let { takeNotes(it, now) } ?: 0
    val deletedNotes = if (pulled.mayDelete) dropNotes(pulled.noteIds!!, now) else 0
    val pulledTags = pulled.tags?.let(::takeTags) ?: 0
    val deletedTags = if (pulled.mayDelete) dropTags(pulled.tagIds!!) else 0
    val (added, removed) = pulled.links?.let { takeLinks(it, pulled.mayDelete, now) } ?: (0 to 0)
    if (pulled.isWholeLibrary) write { tables.syncQueries.setWholeLibrary(now, STORED_ROWS_VERSION) }
    return PullResult(pulledNotes, deletedNotes, pulledTags, deletedTags, added, removed)
}

/** Every column a pull stores is as the server has it. */
private fun StoredNoteRow.isSameAs(server: ServerVersion) = serverUpdatedAtRaw == server.updatedAt &&
    contentHash == server.words.contentHash && hasNoOwnWords &&
    // A create that found its row there took the version and not the metadata.
    pinned == server.pinned && deletedAt == server.deletedAt && updatedAt == server.displayUpdatedAt

private fun LocalNoteDatabase.takeNotes(notes: List<ServerVersion>, now: Long): Int {
    var taken = 0
    var oldestLeft: Long? = null
    // A note can read "synced" while a pin or a trash of it still waits.
    inSteps(notes, { queued(QueueEntityType.NOTE) }) { server, queued ->
        val local = note(server.id)
        // The reader still decides, now against the newest version there is.
        if (local != null && local.isInConflict) markInConflict(server.id, server, now)
        when {
            server.id.value in queued || (local != null && local.hasUnsentWords(emptyList())) ->
                oldestLeft = minOf(oldestLeft ?: server.serverTime, server.serverTime)
            // The cursor has milliseconds and the server microseconds, so the newest row comes every time.
            local != null && (server.isOlderThan(local.serverUpdatedAtRaw) || local.isSameAs(server)) -> Unit
            else -> {
                putNote(server)
                taken++
            }
        }
    }
    write { moveCursor(NOTES, notes.maxOfOrNull { it.serverTime }, oldestLeft) }
    return taken
}

internal fun LocalNoteDatabase.putNote(server: ServerVersion) {
    tables.notesQueries.putServerNote(
        id = server.id.value,
        userId = userId.value,
        pinned = server.pinned,
        deletedAt = server.deletedAt,
        createdAt = server.createdAt,
        updatedAt = server.displayUpdatedAt,
        serverTime = server.serverTime,
        serverTimeRaw = server.updatedAt,
        encryptedPayload = server.words.ciphertext,
        encryptionIv = server.words.iv,
        encryptionVersion = server.words.version.toLong(),
        contentHash = server.words.contentHash,
    )
}

/**
 * Removes the notes the server no longer has. Only a synced one with nothing waiting. One in conflict
 * stays, and the version kept beside it becomes a deletion: the stream can have missed that.
 */
private fun LocalNoteDatabase.dropNotes(onServer: Set<LowercaseUuid>, now: Long): Int {
    val settled = tables.notesQueries.noteStatuses().executeAsList().filter { it.syncStatus != SyncStatus.PENDING }.map { storedId(it.id) }
    var dropped = 0
    inSteps(settled - onServer, { queued(QueueEntityType.NOTE) }) { id, queued ->
        when (tables.notesQueries.statusOf(id.value).executeAsOneOrNull()) {
            SyncStatus.CONFLICT -> markInConflict(id, null, now)
            SyncStatus.SYNCED -> if (id.value !in queued) {
                removeNoteHere(id)
                dropped++
            }
            // Edited, or deleted here, since the pull began.
            SyncStatus.PENDING, null -> Unit
        }
    }
    return dropped
}

private fun LocalNoteDatabase.takeTags(tags: List<PulledTag>): Int {
    var taken = 0
    var oldestLeft: Long? = null
    inSteps(tags, { queued(QueueEntityType.TAG) }) { server, queued ->
        val local = tag(server.id)
        when {
            server.id.value in queued || (local != null && local.syncStatus != SyncStatus.SYNCED) ->
                oldestLeft = minOf(oldestLeft ?: server.serverTime, server.serverTime)
            putTag(server, local) -> taken++
        }
    }
    write { moveCursor(TAGS, tags.maxOfOrNull { it.serverTime }, oldestLeft) }
    return taken
}

/** False when only its time is new. */
internal fun LocalNoteDatabase.putTag(server: PulledTag, local: StoredTag?): Boolean {
    if (local != null && local.name == server.name && local.color == server.color) {
        tables.tagsQueries.setTagSynced(SyncStatus.SYNCED, server.serverTime, server.id.value)
        return false
    }
    tables.tagsQueries.putServerTag(server.id.value, userId.value, server.name, server.color, server.createdAt, server.serverTime)
    return true
}

private fun LocalNoteDatabase.dropTags(onServer: Set<LowercaseUuid>): Int {
    var dropped = 0
    inSteps(tags().map { storedId(it.id) } - onServer, { queued(QueueEntityType.TAG) }) { id, queued ->
        if (id.value !in queued && tag(id)?.syncStatus == SyncStatus.SYNCED) {
            removeTagHere(id)
            dropped++
        }
    }
    return dropped
}

/** What waits here, for the links of a pull. */
private class Waiting(private val links: Set<String>, private val busy: Set<String>) {
    /** A change to the link, or one to its note or its tag. */
    fun holds(link: String) = isQueued(link) || link.split(":").any { it in busy }

    fun isQueued(link: String) = link in links
}

private fun LocalNoteDatabase.waiting() = Waiting(
    queued(QueueEntityType.NOTE_TAG),
    queued(QueueEntityType.NOTE) + queued(QueueEntityType.TAG) + tables.notesQueries.unsyncedIds().executeAsList() +
        tags().filter { it.syncStatus != SyncStatus.SYNCED }.map { it.id },
)

/**
 * Makes the links here the server's (`reconcileNoteTags`): all of them, or those of the note
 * [only]. Returns how many it added and removed.
 *
 * A link stays as it is while a change to it waits, or one to its note or its tag. The web looks at
 * the link alone. But when another device deleted a note that has unsent words here, its links
 * are gone on the server, and the ones here are all that puts them back.
 */
internal fun LocalNoteDatabase.takeLinks(onServer: Set<String>, mayRemove: Boolean, now: Long, only: LowercaseUuid? = null): Pair<Int, Int> {
    val here = (if (only == null) tables.tagsQueries.allLinks().executeAsList() else tagLinks(only)).associateBy { "${it.noteId}:${it.tagId}" }
    // Sent, and not marked so. One the server does not have was never sent, and stays.
    val sent = here.filter { (link, row) -> row.syncStatus != SyncStatus.SYNCED && link in onServer }.keys
    val gone = if (mayRemove) here.filter { (link, row) -> row.syncStatus == SyncStatus.SYNCED && link !in onServer }.keys else emptySet()
    var added = 0
    var removed = 0
    inSteps(sent + gone + (onServer - here.keys), ::waiting) { link, waiting ->
        val (noteId, tagId) = link.split(":")
        when {
            link in sent -> if (!waiting.isQueued(link)) tables.tagsQueries.markLinkSynced(now, noteId, tagId)
            waiting.holds(link) -> Unit
            link in gone -> {
                tables.tagsQueries.removeLink(noteId, tagId)
                removed++
            }
            // The next pull brings the note, and its link then.
            tables.notesQueries.statusOf(noteId).executeAsOneOrNull() != null -> {
                tables.tagsQueries.putServerLink(noteId, tagId, now)
                added++
            }
        }
    }
    return added to removed
}
