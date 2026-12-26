package com.yidhan.core.conflict

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.NoteSavePipeline
import com.yidhan.core.store.NoteWrite

/** What the reader can choose (`resolveConflict` in `src/hooks/useSyncEngine.ts`). */
enum class ConflictChoice {
    /** This device's version. When the note was deleted elsewhere: restore it. */
    LOCAL,

    /** The other device's version. When the note was deleted elsewhere: accept that. */
    SERVER,

    /** Both, as two notes. When the note was deleted elsewhere: keep a copy only. */
    BOTH,
}

/** One of the two versions, as this device can read it. */
sealed interface ConflictVersion {
    data class Opened(val text: NoteText) : ConflictVersion

    /** The ciphertext does not open here. */
    data object Locked : ConflictVersion

    /** The other device deleted the note for good. */
    data object Deleted : ConflictVersion
}

/**
 * Both versions of a note in conflict, decrypted in memory for the conflict screen
 * (`EncryptedConflictModal.tsx`, `NoteConflict.swift`). Never written anywhere.
 */
class ConflictPreview(
    val noteId: LowercaseUuid,
    val local: ConflictVersion,
    val server: ConflictVersion,
    /** Milliseconds since 1970. */
    val localEditedAt: Long,
    /** Null when the other device deleted the note. */
    val serverEditedAt: Long?,
    val shown: Shown,
) {
    /**
     * Which two versions these are. A choice is for them only: when either has changed since, the
     * store writes nothing (`isSameServerWork`).
     */
    data class Shown(
        val localHash: String,
        /** Null when the other device deleted the note. */
        val serverHash: String?,
        val isLocalFaded: Boolean = false,
        val isServerFaded: Boolean = false,
    )

    val isDeletedElsewhere get() = server == ConflictVersion.Deleted
    val isFadedElsewhere get() = shown.isServerFaded && !shown.isLocalFaded

    /**
     * Whether the reader can choose at all. As on the web, no choice may drop, send or copy a
     * version nobody here can read.
     */
    val canChoose get() = local is ConflictVersion.Opened && server != ConflictVersion.Locked

    /** Never prints a note. */
    override fun toString() = "ConflictPreview"

    /** The version [choice] does not keep, as a new note, or null when it makes no copy. Throws when the vault has locked. */
    fun copyOfUnchosen(choice: ConflictChoice, held: HeldKeys, now: Long): NoteWrite? {
        val (version, suffix) = when {
            choice == ConflictChoice.BOTH -> local to KEEP_BOTH_SUFFIX
            isDeletedElsewhere -> return null
            choice == ConflictChoice.LOCAL -> server to CONFLICT_COPY_SUFFIX
            else -> local to CONFLICT_COPY_SUFFIX
        }
        val text = (version as ConflictVersion.Opened).text
        return NoteSavePipeline.prepare(copyTitle(text.title, suffix), text.content, NoteForEditing.new(held.userId), isNew = true, held, now)
    }

    companion object {
        /**
         * [server] is null when the other device deleted the note. Throws
         * [com.yidhan.core.crypto.PlaintextNoteException] for a version that is not encrypted, and
         * [com.yidhan.core.crypto.KeyWipedException] when the vault locks.
         */
        fun open(
            noteId: LowercaseUuid,
            local: StoredNoteFields,
            server: StoredNoteFields?,
            localEditedAt: Long,
            serverEditedAt: Long?,
            shown: Shown,
            held: HeldKeys,
        ): ConflictPreview {
            fun read(fields: StoredNoteFields) = when (val read = NoteCipher.read(fields, noteId, held.userId, held.keys)) {
                is ReadNote.Opened -> ConflictVersion.Opened(read.text)
                ReadNote.Locked -> ConflictVersion.Locked
            }
            return ConflictPreview(noteId, read(local), server?.let(::read) ?: ConflictVersion.Deleted, localEditedAt, serverEditedAt, shown)
        }

        internal const val CONFLICT_COPY_SUFFIX = " (conflict copy)"
        internal const val KEEP_BOTH_SUFFIX = " (copy)"

        /**
         * Cut so that it fits with its suffix, and never inside an emoji. The web does not cut for
         * `(copy)`, so a long title makes that choice fail there. The iPhone cuts for both.
         */
        internal fun copyTitle(title: String, suffix: String): String {
            val cut = title.take(NoteValidation.MAX_TITLE_LENGTH - suffix.length)
            return (if (cut.lastOrNull()?.isHighSurrogate() == true) cut.dropLast(1) else cut) + suffix
        }
    }
}
