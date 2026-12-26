package com.yidhan.store.sync

import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.crypto.EncryptedNote
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.session.HeldKeys
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.QueueEntityType
import com.yidhan.store.QueueOperation
import com.yidhan.store.StoredConflict
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.SyncStatus
import com.yidhan.store.fields
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

// Conflicts that wait for the reader (`src/services/noteConflicts.ts`, `resolveConflict` in
// `src/hooks/useSyncEngine.ts`, `SyncConflictStore.swift`).
//
// A conflict stays in the table until the reader settles it or a send finds nothing left to ask.
// Whether its screen should be open is in the table too, so no one has to be listening when a sync
// finds one: look at openConflicts after every sync and every live change.

/**
 * The notes whose conflict screen should be open, the oldest conflict first. "Not now" takes one
 * off, and no sync puts it back.
 */
fun LocalNoteDatabase.openConflicts(): List<LowercaseUuid> = tables.syncQueries.openConflicts().executeAsList().map(::storedId)

/** "Not now": the conflict stays, and its screen closes until [offerConflicts]. */
fun LocalNoteDatabase.dismissConflict(noteId: LowercaseUuid) {
    write { tables.syncQueries.dismissConflict(noteId.value) }
}

/**
 * Offers the conflicts again that the reader put off: all of them at launch and on a manual
 * refresh, or one when its note is opened. A sync must never call it.
 */
fun LocalNoteDatabase.offerConflicts(noteId: LowercaseUuid? = null) {
    write { if (noteId == null) tables.syncQueries.offerConflicts() else tables.syncQueries.offerConflict(noteId.value) }
}

/**
 * Both versions of a note in conflict, decrypted in memory only. Null when it is in none. Throws
 * [com.yidhan.core.crypto.KeyWipedException] when the vault locks.
 */
fun LocalNoteDatabase.conflictPreview(noteId: LowercaseUuid, held: HeldKeys): ConflictPreview? {
    if (held.userId != userId) throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
    // Read together: a sync can end between the two.
    val (local, kept) = tables.transactionWithResult<Pair<StoredNoteRow, StoredConflict>?> { inConflict(noteId) } ?: return null
    return ConflictPreview.open(
        noteId, local.fields, if (kept.serverDeleted) null else kept.fields,
        localEditedAt = local.localUpdatedAt,
        serverEditedAt = LibraryTime.parse(kept.serverUpdatedAtRaw)?.toEpochMilli(),
        shown(local, kept), held,
    )
}

private fun LocalNoteDatabase.inConflict(noteId: LowercaseUuid): Pair<StoredNoteRow, StoredConflict>? {
    val local = note(noteId)?.takeIf { it.isInConflict } ?: return null
    return conflict(noteId)?.let { local to it }
}

private val StoredConflict.fields
    get() = StoredNoteFields(
        encryptedPayload = serverEncryptedPayload,
        encryptionIv = serverEncryptionIv,
        encryptionVersion = serverEncryptionVersion?.toInt(),
        contentHash = serverContentHash,
    )

private fun shown(local: StoredNoteRow, kept: StoredConflict) = ConflictPreview.Shown(
    localHash = local.contentHash,
    serverHash = kept.serverContentHash,
    isLocalFaded = local.deletedAt != null,
    isServerFaded = kept.serverDeletedAt != null,
)

enum class ConflictResult {
    /** Settled, now or before. */
    RESOLVED,

    /** One of the versions is not the one shown any more. Nothing was written: show the new ones and ask again. */
    CHANGED,
}

/**
 * Writes the reader's choice, all of it or nothing (`resolveConflict`). First the version that was
 * not chosen, as a note of its own. Then the chosen one, and the conflict ends.
 *
 * The choice is queued like an edit. Its send compares again, so a third version is never written
 * over: over this device's version it is a conflict again, and over the other device's it is taken.
 */
internal fun LocalNoteDatabase.resolveConflict(preview: ConflictPreview, choice: ConflictChoice, held: HeldKeys, now: Long): ConflictResult {
    if (held.userId != userId) throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
    check(preview.canChoose) { "A version that does not open cannot be chosen, sent or copied" }
    val copy = preview.copyOfUnchosen(choice, held, now)
    return write {
        val (local, kept) = inConflict(preview.noteId) ?: return@write ConflictResult.RESOLVED
        if (shown(local, kept) != preview.shown) return@write ConflictResult.CHANGED
        copy?.let(::apply)
        when {
            choice != ConflictChoice.LOCAL && kept.serverDeleted -> removeNoteHere(preview.noteId)
            choice != ConflictChoice.LOCAL -> keepServerVersion(preview.noteId, kept, now)
            kept.serverDeleted -> bringBack(preview.noteId, local, now)
            else -> keepLocalVersion(preview.noteId, local, kept, now)
        }
        tables.syncQueries.removeConflict(preview.noteId.value)
        ConflictResult.RESOLVED
    }
}

/** What the reader chose makes every queued change of the note pointless, blocked ones too. */
private fun LocalNoteDatabase.dropNoteChanges(noteId: LowercaseUuid) =
    tables.syncQueueQueries.deleteReplaced(QueueEntityType.NOTE, noteId.value, QueueOperation.entries)

private fun LocalNoteDatabase.enqueueWords(operation: QueueOperation, noteId: LowercaseUuid, words: EncryptedNote, now: Long, pinned: Boolean? = null) =
    enqueue(operation, QueuedEntity.Note(noteId), LocalNoteDatabase.payload(words, pinned), now)

private val StoredNoteRow.words get() = EncryptedNote(encryptedPayload, encryptionIv, contentHash, encryptionVersion.toInt())

private val StoredConflict.words
    get() = EncryptedNote(serverEncryptedPayload!!, serverEncryptionIv!!, serverContentHash!!, serverEncryptionVersion!!.toInt())

/**
 * The version kept here becomes the last one this device has seen. Its pin and its trash go as
 * changes of their own, before the words. The web sends all three in one, which a later edit
 * replaces: the other device's fade would then stay.
 */
private fun LocalNoteDatabase.keepLocalVersion(noteId: LowercaseUuid, local: StoredNoteRow, kept: StoredConflict, now: Long) {
    dropNoteChanges(noteId)
    val raw = kept.serverUpdatedAtRaw!!
    tables.notesQueries.keepWordsOver(contentHash = kept.serverContentHash!!, serverTime = millis(raw), serverTimeRaw = raw, id = noteId.value)
    val entity = QueuedEntity.Note(noteId)
    if (local.pinned != kept.serverPinned) enqueue(QueueOperation.PIN, entity, buildJsonObject { put("pinned", local.pinned) }, now)
    val deletedAt = local.deletedAt
    if (deletedAt != null && kept.serverDeletedAt == null) {
        enqueue(QueueOperation.SOFT_DELETE, entity, buildJsonObject { put("deletedAt", isoTime(deletedAt)) }, now)
    } else if (deletedAt == null && kept.serverDeletedAt != null) {
        enqueue(QueueOperation.RESTORE, entity, JsonObject(emptyMap()), now)
    }
    enqueueWords(QueueOperation.UPDATE, noteId, local.words, now)
}

/**
 * Sent too, though the server showed this version: words from here can have landed on it since, when
 * their answer was lost.
 */
private fun LocalNoteDatabase.keepServerVersion(noteId: LowercaseUuid, kept: StoredConflict, now: Long) {
    dropNoteChanges(noteId)
    val raw = kept.serverUpdatedAtRaw!!
    val words = kept.words
    tables.notesQueries.setServerWords(
        encryptedPayload = words.ciphertext,
        encryptionIv = words.iv,
        encryptionVersion = words.version.toLong(),
        contentHash = words.contentHash,
        serverTime = millis(raw),
        serverTimeRaw = raw,
        syncStatus = SyncStatus.PENDING,
        id = noteId.value,
    )
    tables.notesQueries.setMetadata(
        pinned = kept.serverPinned,
        deletedAt = kept.serverDeletedAt?.let(::millis),
        updatedAt = millis(kept.serverDisplayUpdatedAt ?: raw),
        id = noteId.value,
    )
    enqueueWords(QueueOperation.UPDATE, noteId, words, now)
}

/** Another device deleted the note for good. It is made again, with its tags. */
private fun LocalNoteDatabase.bringBack(noteId: LowercaseUuid, local: StoredNoteRow, now: Long) {
    tables.syncQueueQueries.removeForNote(noteId.value)
    tables.notesQueries.bringBack(noteId.value)
    enqueueWords(QueueOperation.CREATE, noteId, local.words, now, pinned = local.pinned)
    requeueLinks(noteId, now)
}
