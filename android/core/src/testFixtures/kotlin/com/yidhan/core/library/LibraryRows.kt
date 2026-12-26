package com.yidhan.core.library

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.crypto.ValidatedNote
import com.yidhan.core.crypto.flippingBit
import com.yidhan.core.crypto.uuid
import com.yidhan.core.vault.AccountVector
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// Note rows for the library tests. Every note, title and id here is fake.

fun noteId(number: Int): LowercaseUuid = uuid("a0000000-0000-4000-8000-%012d".format(number))

/** Seals rows for one account, as the web stores them. */
class LibraryRows(private val account: AccountVector) {
    private val keys: MasterKey = account.master()

    fun note(
        number: Int,
        title: String,
        content: String = "<p>Body of $title</p>",
        pinned: Boolean = false,
        deletedAt: String? = null,
        updatedAt: String = "2026-12-13T09:00:00.123456+00:00",
        /** Another id seals the note for the wrong row. */
        sealedFor: Int = number,
    ): ServerNoteRow {
        val sealed = NoteCipher.encrypt(ValidatedNote(title, content), noteId(sealedFor), account.userId, keys)
        return ServerNoteRow(
            id = noteId(number),
            userId = account.userId.value,
            fields = StoredNoteFields("", "", sealed.ciphertext, sealed.iv, sealed.version, sealed.contentHash),
            pinned = pinned,
            deletedAt = deletedAt,
            createdAt = "2026-12-01T09:00:00+00:00",
            updatedAt = updatedAt,
        )
    }

    /** One bit of the ciphertext is changed, so it does not open. */
    fun corrupted(number: Int): ServerNoteRow = note(number, "Corrupted").run {
        copy(fields = fields.copy(encryptedPayload = flippingBit(checkNotNull(fields.encryptedPayload), 3)))
    }

    /** No encryption, and the text in the plaintext columns. */
    fun plaintext(number: Int, deletedAt: String? = null) = ServerNoteRow(
        id = noteId(number),
        userId = account.userId.value,
        fields = StoredNoteFields(title = "A plaintext title", content = "<p>Never to be shown</p>"),
        deletedAt = deletedAt,
        updatedAt = "2026-12-13T09:00:00+00:00",
    )

    fun two() = PulledRows(listOf(note(1, "First fake note"), note(2, "Second fake note")))
}

/** The row as the server's JSON. */
fun ServerNoteRow.toJson() = JsonObject(
    mapOf(
        "id" to JsonPrimitive(id.value),
        "user_id" to JsonPrimitive(userId),
        "title" to JsonPrimitive(fields.title),
        "content" to JsonPrimitive(fields.content),
        "encrypted_payload" to JsonPrimitive(fields.encryptedPayload),
        "encryption_iv" to JsonPrimitive(fields.encryptionIv),
        "encryption_version" to JsonPrimitive(fields.encryptionVersion),
        "content_hash" to JsonPrimitive(fields.contentHash),
        "pinned" to JsonPrimitive(pinned),
        "deleted_at" to JsonPrimitive(deletedAt),
        "created_at" to JsonPrimitive(createdAt),
        "updated_at" to JsonPrimitive(updatedAt),
        "display_updated_at" to JsonPrimitive(displayUpdatedAt),
    ),
)
