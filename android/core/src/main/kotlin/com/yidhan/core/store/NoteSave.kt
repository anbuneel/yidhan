package com.yidhan.core.store

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.EncryptedNote
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteValidationException
import com.yidhan.core.crypto.ValidatedNote
import com.yidhan.core.session.HeldKeys

/**
 * One encrypted save, ready for the store. Only [NoteSavePipeline] makes one, so nothing that is
 * unencrypted or over the web's limits can reach a store.
 */
class NoteWrite internal constructor(
    val noteId: LowercaseUuid,
    val userId: LowercaseUuid,
    val encrypted: EncryptedNote,
    /** The note may have no row yet. When this is false and there is no row, the store refuses. */
    val isNew: Boolean,
    /** Milliseconds since 1970. */
    val savedAt: Long,
)

/** The local notes table and sync queue of one user. */
interface NoteWriteStore {
    val userId: LowercaseUuid

    /** Writes the note's row and its queue entry, both or neither. Throws when it wrote nothing. */
    fun apply(write: NoteWrite)
}

/** Why a save did not happen. The words stay on screen every time. */
enum class SaveFailure {
    /** The vault is locked, or the keys are another user's. */
    LOCKED,
    TITLE_TOO_LONG,
    CONTENT_TOO_LONG,

    /** Half an emoji. The phones could not open the note again. */
    BROKEN_CHARACTER,

    /** The store refused or failed: a full disk, another user's store, no permission to edit. */
    WRITE_FAILED,
}

internal class NoteSaveException(val failure: SaveFailure) : Exception(failure.name)

/**
 * Checks and encrypts a save (`createEncryptedNote` and `updateEncryptedNote` in
 * `src/services/encryptedNotes.ts`). The web also sanitizes the HTML. Here it is always what
 * `NoteHtmlSerializer` wrote, or the stored bytes of a note the gate passed, and neither holds
 * anything the sanitizer removes.
 */
internal object NoteSavePipeline {
    /**
     * Throws [NoteSaveException]. [isNew] is apart from [note] because the first save ends it.
     * Only tests pass [iv].
     */
    fun prepare(
        title: String,
        html: String,
        note: NoteForEditing,
        isNew: Boolean,
        held: HeldKeys,
        now: Long,
        iv: ByteArray = AesGcm.randomIv(),
    ): NoteWrite {
        if (held.userId != note.userId) throw NoteSaveException(SaveFailure.LOCKED)
        val encrypted = try {
            NoteCipher.encrypt(ValidatedNote(title, html), note.noteId, note.userId, held.keys, iv)
        } catch (error: NoteValidationException) {
            throw NoteSaveException(
                when (error.reason) {
                    NoteValidationException.Reason.TITLE_TOO_LONG -> SaveFailure.TITLE_TOO_LONG
                    NoteValidationException.Reason.CONTENT_TOO_LONG -> SaveFailure.CONTENT_TOO_LONG
                    NoteValidationException.Reason.UNPAIRED_SURROGATE -> SaveFailure.BROKEN_CHARACTER
                },
            )
        } catch (_: KeyWipedException) {
            throw NoteSaveException(SaveFailure.LOCKED)
        }
        // Wiped on another thread since the last use of the key.
        if (held.keys.isWiped) throw NoteSaveException(SaveFailure.LOCKED)
        return NoteWrite(note.noteId, note.userId, encrypted, isNew, now)
    }
}
