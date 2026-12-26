package com.yidhan.core.letters

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.AesGcmException
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteJson
import com.yidhan.core.crypto.NoteJson.asText
import com.yidhan.core.crypto.SecureBytes
import com.yidhan.core.crypto.parseUtf8Json
import com.yidhan.core.vault.VaultRandom
import com.yidhan.core.vault.isoMilliseconds
import com.yidhan.core.vault.numberValue
import java.security.GeneralSecurityException
import java.time.Instant
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject

// "Share as Letter": the share part of `src/lib/encryption.ts`, and `createNoteShare` in
// `src/services/notes.ts` without its database row.
//
// Each letter has its own random key, never a vault key. The key goes into the link after
// `#`, which a browser does not send, and nowhere else: not into the row, a request or a log.

/**
 * A share token: 16 random bytes as 22 characters of unpadded base64url. The server finds the
 * letter by it, and it is in the AAD, so a letter cannot be moved to another token.
 *
 * The web never decodes a token. It uses the text as typed, and so does this.
 */
class LetterToken private constructor(
    /** As in the link and in `note_shares.share_token`. */
    val value: String,
) {
    override fun equals(other: Any?) = other is LetterToken && other.value == value

    override fun hashCode() = value.hashCode()

    /** Never prints the token: with it, the server gives out the letter's ciphertext. */
    override fun toString() = "LetterToken"

    companion object {
        const val BYTES = 16
        private val PATTERN = Regex("[A-Za-z0-9_-]{22}")

        /** Null unless [text] is exactly 22 characters of the base64url alphabet. */
        fun parse(text: String): LetterToken? = if (PATTERN.matches(text)) LetterToken(text) else null

        internal fun generate(random: VaultRandom) = LetterToken(Base64.encodeUrl(random.bytes(BYTES)))
    }
}

/**
 * A letter's key: 32 random bytes that are the AES-256-GCM key as they are.
 *
 * [wipe] it once the link is built or the letter is read. The link is a `String` and cannot
 * be zeroed.
 */
class LetterKey private constructor(private val storage: SecureBytes) : AutoCloseable {
    val isWiped: Boolean get() = storage.isWiped

    fun wipe() = storage.wipe()

    override fun close() = wipe()

    /**
     * The 43 characters after `#k=`. Only a link may hold them. Throws [KeyWipedException]
     * after a wipe.
     */
    internal fun fragmentText(): String = withBytes { Base64.encodeUrl(it) }

    internal fun <R> withBytes(body: (ByteArray) -> R): R = storage.withBytes(body)

    /** Tests only: the storage, to show that a wipe zeroes it. */
    internal fun rawForTesting(): ByteArray = storage.rawForTesting()

    /** Never prints the key. */
    override fun toString() = "LetterKey"

    companion object {
        const val BYTES = 32
        private val FRAGMENT = Regex("[A-Za-z0-9_-]{43}")

        internal fun generate(random: VaultRandom) = owning(random.bytes(BYTES))

        /** Takes [bytes] over, as [SecureBytes.owning] does. */
        internal fun owning(bytes: ByteArray): LetterKey {
            require(bytes.size == BYTES) { "A letter key is $BYTES bytes" }
            return LetterKey(SecureBytes.owning(bytes))
        }

        /** Reads the 43 characters after `#k=`. Null for another length, padding or alphabet. */
        internal fun parseFragment(text: String): LetterKey? =
            if (FRAGMENT.matches(text)) Base64.decodeUrl(text)?.let(::owning) else null
    }
}

/** One tag as a letter carries it. */
data class LetterTag(val name: String, val color: String)

/** What is inside a letter (`SharePayload`): the note as it was when it was shared. */
@ConsistentCopyVisibility
data class LetterPayload internal constructor(
    val title: String,
    val content: String,
    val tags: List<LetterTag>,
    /** ISO 8601, as `Date.prototype.toISOString` writes it. */
    val sharedAt: String,
) {
    constructor(title: String, content: String, tags: List<LetterTag>, sharedAt: Instant) :
        this(title, content, tags, sharedAt.isoMilliseconds())

    /** Never prints the note. */
    override fun toString() = "LetterPayload"

    /** The bytes the web's `JSON.stringify` writes for the same payload, in its key order. */
    internal fun toJson(): ByteArray {
        val out = StringBuilder(title.length + content.length + 96)
        fun quoted(before: String, text: String) {
            out.append(before)
            NoteJson.appendQuoted(text, out)
        }
        quoted("{\"version\":$VERSION,\"title\":", title)
        quoted(",\"content\":", content)
        out.append(",\"tags\":[")
        tags.forEachIndexed { index, tag ->
            if (index > 0) out.append(',')
            quoted("{\"name\":", tag.name)
            quoted(",\"color\":", tag.color)
            out.append('}')
        }
        quoted("],\"sharedAt\":", sharedAt)
        out.append('}')
        return out.toString().encodeToByteArray()
    }

    internal companion object {
        /** The only payload version there is. */
        const val VERSION = 1

        /**
         * Reads a decrypted payload. Null when it is not one. Stricter than the web, as Swift
         * is: each tag must be a name and a colour, `sharedAt` must be there, and no text may
         * hold half an emoji.
         */
        fun decode(bytes: ByteArray): LetterPayload? {
            val root = parseUtf8Json(bytes) as? JsonObject ?: return null
            if (root["version"].numberValue != VERSION.toDouble()) return null
            val tags = (root["tags"] as? JsonArray ?: return null).map { entry ->
                val tag = entry as? JsonObject ?: return null
                LetterTag(tag["name"].asText() ?: return null, tag["color"].asText() ?: return null)
            }
            return LetterPayload(
                title = root["title"].asText() ?: return null,
                content = root["content"].asText() ?: return null,
                tags = tags,
                sharedAt = root["sharedAt"].asText() ?: return null,
            )
        }
    }
}

/** A sealed letter: what `note_shares` stores and `fetch_shared_note` returns. */
data class EncryptedLetter(
    /** `encrypted_payload`: base64 of `ciphertext || tag`. */
    val ciphertext: String,
    /** `iv`, not `encryption_iv`: base64 of the 12-byte IV. */
    val iv: String,
    /** `encryption_version`. */
    val version: Int,
)

/** A new letter: [token] and [encrypted] for the row, [key] for the link only. */
class NewLetter internal constructor(val token: LetterToken, val key: LetterKey, val encrypted: EncryptedLetter)

/** Why a letter did not open. It carries nothing from the letter or the link. */
class LetterException(val reason: Reason) : GeneralSecurityException(reason.name) {
    enum class Reason {
        /** `encryption_version` is not 1. Nothing was decrypted. */
        UNSUPPORTED_VERSION,

        /** A wrong key or token, or changed bytes. */
        DID_NOT_DECRYPT,

        /** It decrypted, and is not a letter this build reads. */
        MALFORMED_PAYLOAD,
    }
}

object LetterCipher {
    /** The only letter format. */
    const val ENCRYPTION_VERSION = 1

    /** Seals [payload] under a fresh key and token. The caller wipes the key. */
    fun create(payload: LetterPayload): NewLetter = create(payload, VaultRandom.SYSTEM)

    /** Not public: only tests and the vector writer choose the bytes. Drawn in the web's order. */
    internal fun create(payload: LetterPayload, random: VaultRandom): NewLetter {
        val key = LetterKey.generate(random)
        try {
            val token = LetterToken.generate(random)
            val iv = random.bytes(AesGcm.IV_BYTES)
            val sealed = key.withBytes { AesGcm.seal(payload.toJson(), it, iv, aad(token)) }
            return NewLetter(token, key, EncryptedLetter(Base64.encode(sealed), Base64.encode(iv), ENCRYPTION_VERSION))
        } catch (error: Throwable) {
            key.wipe()
            throw error
        }
    }

    /**
     * Opens a letter (`decryptSharePayload`). Throws [LetterException] when it does not open,
     * and [KeyWipedException] for a wiped key.
     */
    fun decrypt(letter: EncryptedLetter, token: LetterToken, key: LetterKey): LetterPayload =
        decrypt(letter, aad(token), key)

    /** Takes the AAD as bytes, so a test can show what a wrong one does. */
    internal fun decrypt(letter: EncryptedLetter, aad: ByteArray, key: LetterKey): LetterPayload {
        if (letter.version != ENCRYPTION_VERSION) throw LetterException(LetterException.Reason.UNSUPPORTED_VERSION)
        val sealed = Base64.decode(letter.ciphertext)
        val iv = Base64.decode(letter.iv)
        if (sealed == null || iv == null) throw LetterException(LetterException.Reason.DID_NOT_DECRYPT)
        val json = try {
            key.withBytes { AesGcm.open(sealed, it, iv, aad) }
        } catch (_: AesGcmException) {
            throw LetterException(LetterException.Reason.DID_NOT_DECRYPT)
        }
        return LetterPayload.decode(json) ?: throw LetterException(LetterException.Reason.MALFORMED_PAYLOAD)
    }

    internal fun aad(token: LetterToken): ByteArray = "share:${token.value}:v1".encodeToByteArray()
}
