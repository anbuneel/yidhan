package com.yidhan.core.crypto

import java.security.GeneralSecurityException
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive

/** How a key check was encrypted. This is the **format**, not `vault.keyCheckVersion`. */
enum class KeyCheckFormat(val number: Int) {
    /** No AAD. Written by early web builds and still stored on some unmigrated accounts. */
    V1(1),

    /** AAD `yidhan-key-check:<userId>:v2`. Everything written today. */
    V2(2),
    ;

    companion object {
        val CURRENT = V2

        /**
         * The format of `vault.keyCheck`: always the current one.
         *
         * `vault.keyCheckVersion` is a counter that starts at 1 and rises with every key
         * change. Reading 1 as format v1 fails every vault unlock, so it is taken here and
         * ignored, to make the wrong reading hard to write.
         */
        fun ofVaultKeyCheck(@Suppress("UNUSED_PARAMETER") keyCheckVersion: Int): KeyCheckFormat = CURRENT

        /**
         * The format that `encryption_key_check_version` names on an unmigrated account
         * (`parseKeyCheckVersion` in `src/lib/vaultMetadata.ts`). [stored] is the raw JSON
         * value, or null when the field is absent.
         *
         * Absent or JSON null means v1. The number or the string 1 or 2 means that format.
         * Anything else gives null, and the caller must refuse to unlock.
         */
        fun ofLegacyKeyCheck(stored: JsonElement?): KeyCheckFormat? {
            if (stored == null || stored is JsonNull) return V1
            if (stored !is JsonPrimitive) return null
            if (stored.isString) {
                // Exact text only: " 1", "01" and "1.0" are unknown.
                return when (stored.content) {
                    "1" -> V1
                    "2" -> V2
                    else -> null
                }
            }
            // JavaScript has one number type, so 1.0 and 1e0 are 1 there. The pattern keeps
            // out true, and text such as "1f" that toDouble() would read.
            if (!JSON_NUMBER.matches(stored.content)) return null
            return when (stored.content.toDouble()) {
                1.0 -> V1
                2.0 -> V2
                else -> null
            }
        }

        internal val JSON_NUMBER = Regex("""-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?""")
    }
}

/**
 * The text `yidhan-key-check-v1` encrypted under the AES half of `K`, never under the KEK
 * (`createKeyCheck` and `verifyKeyCheck` in `src/lib/encryption.ts`). Opening it proves a key
 * is the account's key.
 */
object KeyCheck {
    private val SENTINEL = "yidhan-key-check-v1".encodeToByteArray()

    /** Always in the current format. */
    data class Sealed(
        /** Base64 of `ciphertext || tag`. */
        val keyCheck: String,
        /** Base64 of the 12-byte IV. */
        val keyCheckIv: String,
    ) {
        val format: KeyCheckFormat get() = KeyCheckFormat.CURRENT

        /** Never prints what is stored. */
        override fun toString() = "KeyCheck.Sealed"
    }

    /** Throws [KeyWipedException] for a wiped key. */
    fun create(keys: MasterKey, userId: LowercaseUuid): Sealed =
        keys.withEncryptionKey { create(it, userId, AesGcm.randomIv()) }

    /** Not public: only tests and the vector writer choose an IV. */
    internal fun create(key: ByteArray, userId: LowercaseUuid, iv: ByteArray) = Sealed(
        keyCheck = Base64.encode(AesGcm.seal(SENTINEL, key, iv, aad(userId, KeyCheckFormat.CURRENT))),
        keyCheckIv = Base64.encode(iv),
    )

    /**
     * Whether [keys] open the key check. False for every failure: a wrong or wiped key, a
     * wrong user, the wrong format, changed bytes, or text that is not base64. Never throws.
     */
    fun verify(
        keys: MasterKey,
        keyCheck: String,
        keyCheckIv: String,
        userId: LowercaseUuid,
        format: KeyCheckFormat,
    ): Boolean = try {
        keys.withEncryptionKey { verify(it, keyCheck, keyCheckIv, userId, format) }
    } catch (_: KeyWipedException) {
        false
    }

    internal fun verify(
        key: ByteArray,
        keyCheck: String,
        keyCheckIv: String,
        userId: LowercaseUuid,
        format: KeyCheckFormat,
    ): Boolean {
        val sealed = Base64.decode(keyCheck) ?: return false
        val iv = Base64.decode(keyCheckIv) ?: return false
        return try {
            AesGcm.open(sealed, key, iv, aad(userId, format)).contentEquals(SENTINEL)
        } catch (_: GeneralSecurityException) {
            false
        }
    }

    internal fun aad(userId: LowercaseUuid, format: KeyCheckFormat): ByteArray = when (format) {
        KeyCheckFormat.V1 -> ByteArray(0)
        KeyCheckFormat.V2 -> "yidhan-key-check:${userId.value}:v2".encodeToByteArray()
    }
}
