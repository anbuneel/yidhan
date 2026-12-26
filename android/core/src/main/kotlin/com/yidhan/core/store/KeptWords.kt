package com.yidhan.core.store

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.AesGcmException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.session.HeldKeys
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * Words of the open note that a save could not store when their screen went away
 * (`KeptDraft.swift`). They go back on screen when the note opens again.
 */
class KeptWords(
    val noteId: LowercaseUuid,
    val text: NoteText,
    /** The hash of the version they were written over. Null for a note that was never stored. */
    val basedOn: String?,
) {
    /**
     * For the disk, under the vault's key as a note is: AES-256-GCM and a fresh IV, which comes
     * first. The extra data starts with `kept-words:`, so these never open as a note, nor a note as
     * these, nor either for another user.
     */
    fun seal(held: HeldKeys): ByteArray {
        val plain = JsonObject(
            mapOf("noteId" to noteId.value, "title" to text.title, "content" to text.content, "basedOn" to basedOn).mapValues { JsonPrimitive(it.value) },
        ).toString().toByteArray()
        val iv = AesGcm.randomIv()
        try {
            return iv + held.keys.withEncryptionKey { AesGcm.seal(plain, it, iv, aad(held)) }
        } finally {
            plain.fill(0)
        }
    }

    companion object {
        private fun aad(held: HeldKeys) = "kept-words:${held.userId}".toByteArray()

        /** Null for anything [seal] did not make with this key and user. */
        fun open(sealed: ByteArray, held: HeldKeys): KeptWords? {
            if (sealed.size < AesGcm.IV_BYTES) return null
            val iv = sealed.copyOf(AesGcm.IV_BYTES)
            val plain = try {
                held.keys.withEncryptionKey { AesGcm.open(sealed.copyOfRange(AesGcm.IV_BYTES, sealed.size), it, iv, aad(held)) }
            } catch (_: AesGcmException) {
                return null
            }
            val fields = Json.parseToJsonElement(plain.decodeToString()) as JsonObject
            plain.fill(0)
            fun text(name: String) = (fields[name] as? JsonPrimitive)?.contentOrNull
            return KeptWords(LowercaseUuid.parse(text("noteId").orEmpty()) ?: return null, NoteText(text("title").orEmpty(), text("content").orEmpty()), text("basedOn"))
        }
    }
}
