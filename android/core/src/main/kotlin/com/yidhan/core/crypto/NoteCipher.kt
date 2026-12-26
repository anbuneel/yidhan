package com.yidhan.core.crypto

import java.security.GeneralSecurityException
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/** A note as stored (`EncryptedNote` in `src/lib/encryption.ts`). */
data class EncryptedNote(
    /** Base64 of `ciphertext || tag`: the `encrypted_payload` column. */
    val ciphertext: String,
    /** Base64 of the 12-byte IV: `encryption_iv`. */
    val iv: String,
    /** Base64 of the HMAC: `content_hash`. */
    val contentHash: String,
    /** `encryption_version`. */
    val version: Int,
)

/**
 * The encryption columns of a stored row, from the server or the local store. Null and the
 * empty string both mean "not there", as on the web.
 */
data class StoredNoteFields(
    /** The plaintext columns. Empty on every valid row. */
    val title: String? = null,
    val content: String? = null,
    val encryptedPayload: String? = null,
    val encryptionIv: String? = null,
    val encryptionVersion: Int? = null,
    val contentHash: String? = null,
) {
    /** Never prints what a plaintext column holds. */
    override fun toString() = "StoredNoteFields"
}

/**
 * What reading a stored note gives. A locked note is shown as a locked card, never opened in
 * the editor and never saved over: an empty save would destroy ciphertext another device can
 * still read. It has no text to hand out, so a caller cannot take one for an empty note.
 */
sealed interface ReadNote {
    data class Opened(val text: NoteText) : ReadNote

    data object Locked : ReadNote
}

/**
 * A stored row that is not encrypted, or that still has text in a plaintext column. A data
 * incident, not a locked note: the read must fail for the whole library, and the text must
 * never be shown or logged.
 */
class PlaintextNoteException(val noteId: LowercaseUuid) : Exception("Note $noteId is not encrypted")

/** The ciphertext did not open, or did not hold a title and content. */
class NoteDecryptException : GeneralSecurityException("Note did not decrypt")

/**
 * `encryptNote`, `decryptNote` and `computeContentHash` from `src/lib/encryption.ts`, and the
 * row read on top of them (`decryptNoteIfNeeded` in `src/services/encryptedNotes.ts`).
 */
object NoteCipher {
    /** The only note format. A row with any other version reads as locked. */
    const val ENCRYPTION_VERSION = 1

    /** Encrypts with a fresh random IV. Throws [KeyWipedException] for a wiped key. */
    fun encrypt(note: ValidatedNote, noteId: LowercaseUuid, userId: LowercaseUuid, keys: MasterKey): EncryptedNote =
        encrypt(note, noteId, userId, keys, AesGcm.randomIv())

    /** Not public: only tests and the vector writer choose an IV. */
    internal fun encrypt(
        note: ValidatedNote,
        noteId: LowercaseUuid,
        userId: LowercaseUuid,
        keys: MasterKey,
        iv: ByteArray,
    ): EncryptedNote {
        val json = NoteJson.encode(note.title, note.content)
        val sealed = keys.withEncryptionKey { AesGcm.seal(json, it, iv, aad(noteId.value, userId.value)) }
        return EncryptedNote(
            ciphertext = Base64.encode(sealed),
            iv = Base64.encode(iv),
            contentHash = keys.withHashKey { hmac(json, it) },
            version = ENCRYPTION_VERSION,
        )
    }

    /**
     * Throws [NoteDecryptException] when the note does not open, and [KeyWipedException] for a
     * wiped key, also one wiped on another thread while this ran.
     */
    fun decrypt(ciphertext: String, iv: String, noteId: LowercaseUuid, userId: LowercaseUuid, keys: MasterKey): NoteText =
        keys.withEncryptionKey { decrypt(ciphertext, iv, aad(noteId.value, userId.value), it) }

    /** Takes the AAD as bytes, so a test can show what a wrong one does. */
    internal fun decrypt(ciphertext: String, iv: String, aad: ByteArray, key: ByteArray): NoteText {
        val sealed = Base64.decode(ciphertext) ?: throw NoteDecryptException()
        val ivBytes = Base64.decode(iv) ?: throw NoteDecryptException()
        val json = try {
            AesGcm.open(sealed, key, ivBytes, aad)
        } catch (_: GeneralSecurityException) {
            throw NoteDecryptException()
        }
        return NoteJson.decode(json) ?: throw NoteDecryptException()
    }

    /**
     * Reads a stored row.
     *
     * - No encryption fields at all, or text in a plaintext column: throws
     *   [PlaintextNoteException], whatever else the row holds and whether or not the key is
     *   wiped. The web checks in the other order and would lock a half-encrypted row that
     *   still carries text; this is stricter, as on iOS.
     * - Empty plaintext columns and it does not open: [ReadNote.Locked]. That covers a missing
     *   field, a format this build does not know, a wrong key and changed bytes.
     * - The key was wiped, before or while this ran: throws [KeyWipedException]. Nothing is
     *   wrong with the note, so a caller must drop the whole read, and not show or store the
     *   note as locked.
     */
    fun read(fields: StoredNoteFields, noteId: LowercaseUuid, userId: LowercaseUuid, keys: MasterKey): ReadNote {
        requireEncrypted(fields, noteId)
        val payload = fields.encryptedPayload.orEmpty()
        val iv = fields.encryptionIv.orEmpty()
        if (payload.isEmpty() || iv.isEmpty() || fields.contentHash.isNullOrEmpty() || fields.encryptionVersion != ENCRYPTION_VERSION) {
            return ReadNote.Locked
        }
        return try {
            ReadNote.Opened(decrypt(payload, iv, noteId, userId, keys))
        } catch (_: NoteDecryptException) {
            ReadNote.Locked
        }
    }

    /** The first rule of [read] alone, for a row that must not be decrypted: one in the trash. */
    fun requireEncrypted(fields: StoredNoteFields, noteId: LowercaseUuid) {
        val hasNothing = fields.encryptedPayload.isNullOrEmpty() && fields.encryptionIv.isNullOrEmpty() &&
            fields.encryptionVersion == null && fields.contentHash.isNullOrEmpty()
        if (hasNothing || !fields.title.isNullOrEmpty() || !fields.content.isNullOrEmpty()) throw PlaintextNoteException(noteId)
    }

    /**
     * HMAC-SHA-256 over `JSON.stringify({ title, content })`, in base64. The sync engine
     * compares it to tell whether two copies hold the same text.
     */
    fun contentHash(title: String, content: String, keys: MasterKey): String =
        keys.withHashKey { hmac(NoteJson.encode(title, content), it) }

    internal fun aad(noteId: String, userId: String): ByteArray = "$noteId:$userId".encodeToByteArray()

    private fun hmac(data: ByteArray, key: ByteArray): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return Base64.encode(mac.doFinal(data))
    }
}
