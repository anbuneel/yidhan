package com.yidhan.core.store

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.editor.EditableNote
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.ReadOnlyReason
import com.yidhan.core.session.HeldKeys
import java.util.UUID

/**
 * A note the editor may open and save. It is new, or it decrypted and passed the fidelity gate.
 * Only this file makes one, and a save needs one. So a locked note, and a note the gate refused,
 * can never be saved over.
 */
class NoteForEditing private constructor(
    val noteId: LowercaseUuid,
    val userId: LowercaseUuid,
    /** The decrypted title, as stored. */
    val title: String,
    /** The body the editor opens. */
    val body: EditableNote,
    /** It has no row yet. The first save makes one. */
    val isNew: Boolean,
) {
    /** What opening a stored row gives. */
    sealed interface Opening {
        class Editable(val note: NoteForEditing) : Opening

        /** It decrypted, but the editor cannot keep it byte for byte. */
        data class ReadOnly(val reason: ReadOnlyReason) : Opening

        /** The ciphertext did not open. Another device may still read it. */
        data object Locked : Opening
    }

    companion object {
        /** An empty note with a fresh id, or with that of a note whose words were kept and never stored ([KeptWords]). */
        fun new(userId: LowercaseUuid, noteId: LowercaseUuid = LowercaseUuid(UUID.randomUUID())): NoteForEditing {
            val empty = openNote("") as NoteOpening.Editable
            return NoteForEditing(noteId, userId, title = "", empty.note, isNew = true)
        }

        /**
         * Decrypts a stored row and runs the fidelity gate on it. Throws
         * [com.yidhan.core.crypto.PlaintextNoteException] for a row that is not encrypted, and
         * [KeyWipedException] when the vault locks first: the note is not locked then, the vault is.
         */
        fun open(fields: StoredNoteFields, noteId: LowercaseUuid, held: HeldKeys): Opening {
            val text = when (val read = NoteCipher.read(fields, noteId, held.userId, held.keys)) {
                is ReadNote.Opened -> read.text
                ReadNote.Locked -> if (held.keys.isWiped) throw KeyWipedException() else return Opening.Locked
            }
            return when (val opening = openNote(text.content)) {
                is NoteOpening.ReadOnly -> Opening.ReadOnly(opening.reason)
                is NoteOpening.Editable -> Opening.Editable(NoteForEditing(noteId, held.userId, text.title, opening.note, isNew = false))
            }
        }
    }
}
