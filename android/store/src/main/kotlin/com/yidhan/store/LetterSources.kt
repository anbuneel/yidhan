package com.yidhan.store

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.letters.LetterRefusal
import com.yidhan.core.letters.LetterSource
import com.yidhan.core.letters.LetterSourceRead
import com.yidhan.core.letters.LetterTag
import com.yidhan.core.session.HeldKeys
import com.yidhan.store.sync.hasNoOwnWords
import com.yidhan.store.sync.isInConflict
import java.text.Collator

/** What the tables say of a note at one moment. */
private class NoteAndTags(val row: StoredNoteRow, val isInConflict: Boolean, val isSynced: Boolean, val tags: List<StoredTag>)

/**
 * The note as a letter carries it, or why it may not be shared (`LetterSourceStore.swift`). Only a note
 * that the server holds just so, its tags too, is shared: a letter never says more than the account does.
 * Throws [com.yidhan.core.crypto.KeyWipedException] when the vault locks.
 */
fun LocalNoteDatabase.letterSource(noteId: LowercaseUuid, held: HeldKeys): LetterSourceRead {
    if (held.userId != userId) return LetterSourceRead.Refused(LetterRefusal.OTHER_USER)
    val note = tables.transactionWithResult<NoteAndTags?> {
        val row = note(noteId) ?: return@transactionWithResult null
        val links = tagLinks(noteId)
        val tags = links.mapNotNull { tables.tagsQueries.tagById(it.tagId).executeAsOneOrNull() }
        val isQueued = tables.syncQueueQueries.isQueued(QueueEntityType.NOTE, noteId.value).executeAsOne() ||
            tables.syncQueueQueries.queuedIds(QueueEntityType.NOTE_TAG).executeAsList().any { it.startsWith("$noteId:") }
        val isSynced = row.syncStatus == SyncStatus.SYNCED && row.hasNoOwnWords && !isQueued &&
            links.all { it.syncStatus == SyncStatus.SYNCED } && tags.all { it.syncStatus == SyncStatus.SYNCED } &&
            // A link to a tag that is not here is not all the server has.
            links.size == tags.size
        NoteAndTags(row, row.isInConflict || conflict(noteId) != null, isSynced, tags)
    } ?: return LetterSourceRead.Refused(LetterRefusal.MISSING)

    val row = note.row
    val refusal = when {
        row.userId != userId.value -> LetterRefusal.OTHER_USER
        row.deletedAt != null -> LetterRefusal.IN_TRASH
        note.isInConflict -> LetterRefusal.CONFLICT
        !note.isSynced -> LetterRefusal.NOT_SYNCED
        else -> null
    }
    if (refusal != null) return LetterSourceRead.Refused(refusal)
    val text = (NoteCipher.read(row.fields, noteId, userId, held.keys) as? ReadNote.Opened)?.text ?: return LetterSourceRead.Refused(LetterRefusal.LOCKED)
    // In the library's order.
    val names = Collator.getInstance()
    val tags = note.tags.sortedWith { a, b -> names.compare(a.name, b.name) }.map { LetterTag(it.name, it.color) }
    return LetterSourceRead.Ready(LetterSource(text.title, text.content, tags, row.contentHash))
}
