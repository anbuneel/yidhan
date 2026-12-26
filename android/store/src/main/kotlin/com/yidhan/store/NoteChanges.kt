package com.yidhan.store

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.TagNameProblem
import com.yidhan.core.library.TagRules
import com.yidhan.core.store.StarterNote
import com.yidhan.store.sync.QueuedEntity
import com.yidhan.store.sync.enqueue
import com.yidhan.store.sync.enqueueLink
import com.yidhan.store.sync.isInConflict
import com.yidhan.store.sync.isoTime
import com.yidhan.store.sync.removeNoteHere
import com.yidhan.store.sync.removeTagHere
import java.util.UUID
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

// Pin, trash and tags on this device (`src/services/offlineNotes.ts`, `offlineTags.ts`,
// `NoteMutations.swift`). Each starts with checkWritable, then changes the row and queues the
// change in one transaction. Each returns false when there was nothing to change, such as a
// second tap, and has then written nothing.
//
// A note in conflict can be pinned, trashed and restored, as on the web. It stays in conflict:
// only the reader's choice ends that. The iPhone refuses instead. It cannot be deleted for good:
// that would take the other device's version too, which the reader may not have seen
// (`DECISIONS.md`, 2026-12-26).

/** Why a change was refused. Nothing was written. */
class ChangeRefusedException(val reason: Reason) : Exception(reason.name) {
    enum class Reason {
        /** Not on this device: another one deleted it, or it was never pulled. */
        NOTE_MISSING,

        /** Only a restore and a permanent delete are for a note in the trash. */
        NOTE_IN_TRASH,

        /** A permanent delete is only for a note in the trash. */
        NOTE_NOT_IN_TRASH,

        /** A permanent delete waits until the reader has chosen a version. */
        NOTE_IN_CONFLICT,
        TAG_MISSING,
        TAG_NAME_EMPTY,
        TAG_NAME_TOO_LONG,
        TAG_NAME_TAKEN,
    }
}

private fun refuse(reason: ChangeRefusedException.Reason): Nothing = throw ChangeRefusedException(reason)

private fun <R> LocalNoteDatabase.change(body: () -> R): R {
    checkWritable(userId)
    return tables.transactionWithResult { body() }
}

private val EMPTY = JsonObject(emptyMap())

private fun LocalNoteDatabase.noteToChange(id: LowercaseUuid): StoredNoteRow = note(id) ?: refuse(ChangeRefusedException.Reason.NOTE_MISSING)

private fun LocalNoteDatabase.noteInLibrary(id: LowercaseUuid): StoredNoteRow =
    noteToChange(id).also { if (it.deletedAt != null) refuse(ChangeRefusedException.Reason.NOTE_IN_TRASH) }

/** Pins or unpins a note. */
fun LocalNoteDatabase.setPinned(id: LowercaseUuid, pinned: Boolean, now: Long): Boolean = change {
    if (noteInLibrary(id).pinned == pinned) return@change false
    tables.notesQueries.setPinned(pinned, now, id.value)
    enqueue(QueueOperation.PIN, QueuedEntity.Note(id), buildJsonObject { put("pinned", pinned) }, now)
    true
}

fun LocalNoteDatabase.moveToTrash(id: LowercaseUuid, now: Long): Boolean = change {
    if (noteToChange(id).deletedAt != null) return@change false
    tables.notesQueries.setDeletedAt(now, now, id.value)
    enqueue(QueueOperation.SOFT_DELETE, QueuedEntity.Note(id), buildJsonObject { put("deletedAt", isoTime(now)) }, now)
    true
}

fun LocalNoteDatabase.restoreFromTrash(id: LowercaseUuid, now: Long): Boolean = change {
    if (noteToChange(id).deletedAt == null) return@change false
    tables.notesQueries.setDeletedAt(null, now, id.value)
    enqueue(QueueOperation.RESTORE, QueuedEntity.Note(id), EMPTY, now)
    true
}

/**
 * Deletes a note in the trash for good, with its tag links and all that is queued for it. The delete is sent even for a note the server never confirmed: its create can have
 * landed with the answer lost.
 */
fun LocalNoteDatabase.deletePermanently(id: LowercaseUuid, now: Long): Boolean = change {
    val row = note(id) ?: return@change false
    if (row.deletedAt == null) refuse(ChangeRefusedException.Reason.NOTE_NOT_IN_TRASH)
    if (row.isInConflict) refuse(ChangeRefusedException.Reason.NOTE_IN_CONFLICT)
    removeNoteHere(id)
    enqueue(QueueOperation.DELETE, QueuedEntity.Note(id), EMPTY, now)
    true
}

/**
 * Deletes those of [ids] that are in the trash for good, in one transaction. One restored since then
 * stays, and so does one in conflict. Returns the ones in conflict.
 */
fun LocalNoteDatabase.deletePermanently(ids: List<LowercaseUuid>, now: Long): List<LowercaseUuid> = change {
    val (inConflict, others) = ids.filter { note(it)?.deletedAt != null }.partition { note(it)!!.isInConflict }
    others.forEach { deletePermanently(it, now) }
    inConflict
}

// A note's tags. They do not move the note's date: the server's does not move, so the next pull
// would put it back.

fun LocalNoteDatabase.addTag(tagId: LowercaseUuid, noteId: LowercaseUuid, now: Long): Boolean = change {
    noteInLibrary(noteId)
    if (tag(tagId) == null) refuse(ChangeRefusedException.Reason.TAG_MISSING)
    if (tables.tagsQueries.addLink(noteId.value, tagId.value).value == 0L) return@change false
    enqueueLink(QueueOperation.ADD_TAG, noteId, tagId, now)
    true
}

fun LocalNoteDatabase.removeTag(tagId: LowercaseUuid, noteId: LowercaseUuid, now: Long): Boolean = change {
    noteInLibrary(noteId)
    if (tables.tagsQueries.removeLink(noteId.value, tagId.value).value == 0L) return@change false
    enqueueLink(QueueOperation.REMOVE_TAG, noteId, tagId, now)
    true
}

// Tags

private fun LocalNoteDatabase.checkedName(name: String, except: LowercaseUuid? = null): String {
    val trimmed = TagRules.trimmed(name)
    when (TagRules.problem(trimmed, others = tags().filter { it.id != except?.value }.map { it.name })) {
        null -> return trimmed
        TagNameProblem.EMPTY -> refuse(ChangeRefusedException.Reason.TAG_NAME_EMPTY)
        TagNameProblem.TOO_LONG -> refuse(ChangeRefusedException.Reason.TAG_NAME_TOO_LONG)
        TagNameProblem.TAKEN -> refuse(ChangeRefusedException.Reason.TAG_NAME_TAKEN)
    }
}

private fun tagPayload(name: String, color: String) = buildJsonObject {
    put("name", name)
    put("color", color)
}

/** Makes a tag and returns its id. */
fun LocalNoteDatabase.createTag(name: String, now: Long): LowercaseUuid = change {
    insertTag(checkedName(name), TagRules.DEFAULT_COLOR, now)
}

/** [name] has been checked. */
internal fun LocalNoteDatabase.insertTag(name: String, color: String, now: Long): LowercaseUuid {
    val id = LowercaseUuid(UUID.randomUUID())
    tables.tagsQueries.insertNewTag(id.value, userId.value, name, color, now)
    enqueue(QueueOperation.CREATE, QueuedEntity.Tag(id), tagPayload(name, color), now)
    return id
}

fun LocalNoteDatabase.renameTag(id: LowercaseUuid, name: String, now: Long): Boolean = change {
    val tag = tag(id) ?: refuse(ChangeRefusedException.Reason.TAG_MISSING)
    val stored = checkedName(name, except = id)
    if (stored == tag.name) return@change false
    tables.tagsQueries.renameTag(stored, now, id.value)
    enqueue(QueueOperation.UPDATE, QueuedEntity.Tag(id), tagPayload(stored, tag.color), now)
    true
}

/** Deletes a tag, its links to notes and all that is queued for them. The notes stay. */
fun LocalNoteDatabase.deleteTag(id: LowercaseUuid, now: Long): Boolean = change {
    if (tag(id) == null) return@change false
    removeTagHere(id)
    enqueue(QueueOperation.DELETE, QueuedEntity.Tag(id), EMPTY, now)
    true
}

/**
 * Writes a new account's starter notes (`createStarterNotes` in `PassphraseSetup.tsx`), all of
 * them or none. False, with nothing written, when there is a note or a queued change
 * here: they are for an empty account.
 */
fun LocalNoteDatabase.addStarterNotes(notes: List<StarterNote>): Boolean = change {
    if (tables.notesQueries.isStoreUsed().executeAsOne()) return@change false
    for (note in notes) {
        apply(note.write)
        if (note.pinned) setPinned(note.write.noteId, true, note.write.savedAt)
    }
    true
}
