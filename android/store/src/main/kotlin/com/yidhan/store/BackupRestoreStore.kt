package com.yidhan.store

import com.yidhan.core.backup.BackupRestorePlan
import com.yidhan.core.backup.PreparedRestore
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.session.HeldKeys
import com.yidhan.store.sync.QueuedEntity
import com.yidhan.store.sync.enqueue
import com.yidhan.store.sync.enqueueLink
import com.yidhan.store.sync.storedId
import java.util.UUID

/** What one restore wrote. */
data class RestoreResult(
    val notes: Int,
    /** Notes of the file left out because they are here. */
    val alreadyHere: Int,
    val newTags: Int,
)

/**
 * The notes here that have the words of a note in [restore] and that this device can open, for
 * [restoreBackup]. A locked note, one in the trash and one in conflict do not count: the restored
 * one is then the only one that can be read, or that is sure to stay. Decrypts, so call it off the
 * main thread.
 */
fun LocalNoteDatabase.sameNotes(restore: PreparedRestore, held: HeldKeys): Set<LowercaseUuid> {
    val hashes = restore.notes.mapTo(mutableSetOf()) { it.encrypted.contentHash }
    return tables.notesQueries.hashesInLibrary().executeAsList().filter { it.contentHash in hashes }.mapNotNull { storedId(it.id) }
        .filterTo(mutableSetOf()) { id -> note(id)?.let { NoteCipher.read(it.fields, id, held.userId, held.keys) } is ReadNote.Opened }
}

/**
 * Writes a restore: the tags this account lacks, the notes and their tags, each with its queued
 * change, in one transaction. All of it or none (`BackupRestoreStore.swift`, `importFile` in
 * `src/utils/importFile.ts`).
 *
 * - Every note is a new one, so nothing here is written over. It keeps its own two dates.
 * - The file holds no ids. A note is taken for one of [same] when their words are equal and they
 *   were created at the same moment, or the file does not say when. It is then left out, so
 *   restoring a file twice adds nothing. The web and the iPhone add every note again.
 * - A tag of the file is the one here with its name, in any letter case, which stays as it is. A
 *   new one whose name is taken refuses the restore with a `BackupRefusedException`.
 * - [beforeEnd] is the last thing asked before it is all there. When that throws, nothing is.
 *
 * A thousand notes take a second or more on an old phone, so call it off the main thread.
 */
fun LocalNoteDatabase.restoreBackup(restore: PreparedRestore, same: Set<LowercaseUuid>, now: Long, beforeEnd: () -> Unit = {}): RestoreResult {
    checkWritable(restore.userId)
    return tables.transactionWithResult {
        val existing = tags()
        val matches = BackupRestorePlan.matchTags(restore.tags, existing.map { it.name })
        val tagIds = restore.tags.zip(matches) { tag, match -> tag.key to (match?.let { checkNotNull(storedId(existing[it].id)) } ?: insertTag(tag.name, tag.color, now)) }.toMap()

        val here = tables.notesQueries.hashesInLibrary().executeAsList().filter { storedId(it.id) in same }
            .groupBy { it.contentHash }.mapValues { (_, notes) -> notes.toMutableList() }
        // Each note here stands for one of the file's. The ones with a date choose first: another would take any.
        val new = restore.notes.sortedByDescending { it.hasDate }.filterNot { note ->
            val equal = here[note.encrypted.contentHash] ?: mutableListOf()
            val match = equal.firstOrNull { !note.hasDate || it.createdAt == note.createdAt }
            match != null && equal.remove(match)
        }.toSet()
        // In the file's order.
        for (note in restore.notes) if (note in new) insertRestored(note, now)
        betweenRowAndQueue()
        // After every note and tag, so the queue sends each link once both are on the server.
        for (note in restore.notes) if (note in new) for (tag in note.tagKeys.map(tagIds::getValue).distinct()) {
            tables.tagsQueries.addLink(note.id.value, tag.value)
            enqueueLink(QueueOperation.ADD_TAG, note.id, tag, now)
        }
        beforeEnd()
        RestoreResult(new.size, restore.notes.size - new.size, matches.count { it == null })
    }
}

private fun LocalNoteDatabase.insertRestored(note: PreparedRestore.Note, now: Long) {
    tables.notesQueries.insertRestored(
        id = note.id.value,
        userId = userId.value,
        pinned = note.pinned,
        createdAt = note.createdAt,
        updatedAt = note.updatedAt,
        now = now,
        encryptedPayload = note.encrypted.ciphertext,
        encryptionIv = note.encrypted.iv,
        encryptionVersion = note.encrypted.version.toLong(),
        contentHash = note.encrypted.contentHash,
    )
    // The send takes the two dates from the row.
    enqueue(QueueOperation.CREATE, QueuedEntity.Note(note.id), LocalNoteDatabase.payload(note.encrypted, note.pinned), now)
}
