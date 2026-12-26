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
 * a finished pull has read, so a send never moves it past another device's change. The web takes
 * the newest synced row's, which a send does move.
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
 * Stores one pull, all of it or none. What waits here is read inside the transaction, so a change
 * made while the pull was on the network is seen and kept.
 */
internal fun LocalNoteDatabase.applyPull(pulled: PulledRows, now: Long): PullResult = write {
    val pulledNotes = pulled.notes?.let { takeNotes(it, now) } ?: 0
    val deletedNotes = if (pulled.mayDelete) dropNotes(pulled.noteIds!!) else 0
    val pulledTags = pulled.tags?.let(::takeTags) ?: 0
    val deletedTags = if (pulled.mayDelete) dropTags(pulled.tagIds!!) else 0
    val (added, removed) = pulled.links?.let { takeLinks(it, pulled.mayDelete, now) } ?: (0 to 0)
    if (pulled.isWholeLibrary) tables.syncQueries.setWholeLibrary(now, STORED_ROWS_VERSION)
    PullResult(pulledNotes, deletedNotes, pulledTags, deletedTags, added, removed)
}

/** Every column a pull stores is as the server has it. */
internal fun StoredNoteRow.isSameAs(server: ServerVersion) = serverUpdatedAtRaw == server.updatedAt &&
    contentHash == server.words.contentHash && hasNoOwnWords &&
    // A create that found its row there took the version and not the metadata.
    pinned == server.pinned && deletedAt == server.deletedAt && updatedAt == server.displayUpdatedAt

private fun LocalNoteDatabase.takeNotes(notes: List<ServerVersion>, now: Long): Int {
    // A note can read "synced" while a pin or a trash of it still waits.
    val queued = queued(QueueEntityType.NOTE)
    var taken = 0
    var oldestLeft: Long? = null
    for (server in notes) {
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
    moveCursor(NOTES, notes.maxOfOrNull { it.serverTime }, oldestLeft)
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

/** Removes the notes the server no longer has. Only a synced one with nothing waiting. */
private fun LocalNoteDatabase.dropNotes(onServer: Set<LowercaseUuid>): Int {
    val queued = queued(QueueEntityType.NOTE)
    val gone = tables.notesQueries.noteStatuses().executeAsList()
        .filter { it.syncStatus == SyncStatus.SYNCED && it.id !in queued }
        .map { storedId(it.id) } - onServer
    gone.forEach(::removeNoteHere)
    return gone.size
}

private fun LocalNoteDatabase.takeTags(tags: List<PulledTag>): Int {
    val queued = queued(QueueEntityType.TAG)
    var taken = 0
    var oldestLeft: Long? = null
    for (server in tags) {
        val local = tag(server.id)
        when {
            server.id.value in queued || (local != null && local.syncStatus != SyncStatus.SYNCED) ->
                oldestLeft = minOf(oldestLeft ?: server.serverTime, server.serverTime)
            putTag(server, local) -> taken++
        }
    }
    moveCursor(TAGS, tags.maxOfOrNull { it.serverTime }, oldestLeft)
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
    val queued = queued(QueueEntityType.TAG)
    val gone = tags().filter { it.syncStatus == SyncStatus.SYNCED && it.id !in queued }.map { storedId(it.id) } - onServer
    gone.forEach(::removeTagHere)
    return gone.size
}

/**
 * Makes the links here the server's (`reconcileNoteTags`): all of them, or those of the note
 * [only]. Returns how many it added and removed.
 *
 * A link stays as it is while a change to it waits, or one to its note or its tag. The web looks at
 * the link alone. But when another device deleted a note that has unsent words here, its links
 * are gone on the server, and the ones here are all that puts them back.
 */
internal fun LocalNoteDatabase.takeLinks(onServer: Set<String>, mayRemove: Boolean, now: Long, only: LowercaseUuid? = null): Pair<Int, Int> {
    val notes = tables.notesQueries.noteStatuses().executeAsList()
    val notesHere = notes.mapTo(mutableSetOf()) { it.id }
    val busy = queued(QueueEntityType.NOTE) + queued(QueueEntityType.TAG) +
        notes.filter { it.syncStatus != SyncStatus.SYNCED }.map { it.id } +
        tags().filter { it.syncStatus != SyncStatus.SYNCED }.map { it.id }
    val queued = queued(QueueEntityType.NOTE_TAG)
    fun waits(link: String, noteId: String, tagId: String) = link in queued || noteId in busy || tagId in busy

    val here = (if (only == null) tables.tagsQueries.allLinks().executeAsList() else tagLinks(only)).associateBy { "${it.noteId}:${it.tagId}" }
    var removed = 0
    for ((link, row) in here) when {
        link in queued -> Unit
        // Sent, and not marked so. One the server does not have was never sent, and stays.
        row.syncStatus != SyncStatus.SYNCED -> if (link in onServer) tables.tagsQueries.markLinkSynced(now, row.noteId, row.tagId)
        mayRemove && link !in onServer && !waits(link, row.noteId, row.tagId) -> {
            tables.tagsQueries.removeLink(row.noteId, row.tagId)
            removed++
        }
    }
    var added = 0
    for (link in onServer - here.keys) {
        val (noteId, tagId) = link.split(":")
        // The next pull brings the note, and its link then.
        if (noteId !in notesHere || waits(link, noteId, tagId)) continue
        tables.tagsQueries.putServerLink(noteId, tagId, now)
        added++
    }
    return added to removed
}
