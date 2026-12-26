package com.yidhan.core.vault

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.Argon2id
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyCheck
import com.yidhan.core.crypto.KeyCheckFormat
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// Reading `user_metadata.vault` (`src/lib/vaultMetadata.ts`).
//
// These types are for reading only. A write never encodes one of them back as the whole
// vault: it merges `jsonFields` into the raw object the server returned, so a field this
// build does not know survives.

/** 64 bytes of `K` and the 16-byte tag, for both kinds of wrap. */
private const val WRAPPED_KEY_BYTES = MasterKey.BYTES + AesGcm.TAG_BYTES

/** Whether this is base64, as `atob` reads it, of exactly [count] bytes. */
private fun String.isBase64Of(count: Int): Boolean = Base64.decode(this)?.size == count

/** `vault.recoveryWrap`: `K` wrapped under the recovery key. */
data class RecoveryWrapMetadata(
    /** Bound into the AAD. Rises each time a new recovery key replaces the old one. */
    val recoveryVersion: Int,
    /** Base64 of `ciphertext || tag`: 80 bytes. */
    val wrappedKey: String,
    /** Base64 of the 12-byte IV. */
    val wrapIv: String,
    /** ISO 8601 time. May be empty: the web checks only that it is a string. */
    val createdAt: String,
) {
    /** Never prints what is stored. */
    override fun toString() = "RecoveryWrapMetadata"

    /** What a client finds in `vault.recoveryWrap`. */
    sealed interface Read {
        data object Absent : Read
        data class Valid(val recoveryWrap: RecoveryWrapMetadata) : Read

        /** A newer format. Never replaced, never written over. */
        data object Unsupported : Read

        /** Cannot open anything. Never written over. */
        data object Malformed : Read
    }

    /** The whole `recoveryWrap` object, as the web writes a new one. */
    internal fun toJson() = JsonObject(
        mapOf(
            "version" to JsonPrimitive(SCHEMA_VERSION),
            "recoveryVersion" to JsonPrimitive(recoveryVersion),
            "wrappedKey" to JsonPrimitive(wrappedKey),
            "wrapIv" to JsonPrimitive(wrapIv),
            "createdAt" to JsonPrimitive(createdAt),
        ),
    )

    companion object {
        const val SCHEMA_VERSION = 1

        /** Classifies `vault.recoveryWrap` as `readRecoveryWrap` does. Never throws. */
        fun read(raw: JsonElement?): Read {
            if (raw == null || raw is JsonNull) return Read.Absent
            if (raw !is JsonObject) return Read.Malformed
            if (raw["version"].positiveInteger != SCHEMA_VERSION) return Read.Unsupported
            return Read.Valid(
                RecoveryWrapMetadata(
                    recoveryVersion = raw["recoveryVersion"].positiveInteger ?: return Read.Malformed,
                    wrappedKey = raw["wrappedKey"].stringValue?.takeIf { it.isBase64Of(WRAPPED_KEY_BYTES) } ?: return Read.Malformed,
                    wrapIv = raw["wrapIv"].stringValue?.takeIf { it.isBase64Of(AesGcm.IV_BYTES) } ?: return Read.Malformed,
                    createdAt = raw["createdAt"].stringValue ?: return Read.Malformed,
                ),
            )
        }
    }
}

/** `user_metadata.vault`: `K` wrapped under a KEK from the passphrase. */
data class VaultMetadata(
    /** Bound into the AAD. Starts at 1 and rises with every passphrase change. */
    val wrapVersion: Int,
    val kekSalt: String,
    val wrappedKey: String,
    val wrapIv: String,
    val keyCheck: String,
    val keyCheckIv: String,
    /** A counter that rises with every key change, not the key-check format. */
    val keyCheckVersion: Int,
    val migratedAt: String,
    /** Present only when a valid recovery wrap is stored. */
    val recoveryWrap: RecoveryWrapMetadata?,
) {
    /** Never prints what is stored. */
    override fun toString() = "VaultMetadata"

    /** What a client finds in `user_metadata.vault`. */
    sealed interface Read {
        /** Never migrated. Legacy unlock. */
        data object Absent : Read
        data class Valid(val vault: VaultMetadata) : Read

        /** A vault version this build does not know. Use the legacy fields; never write over it. */
        data object Unsupported : Read

        /** A version-1 vault that is not complete. Use the legacy fields; never write over it. */
        data object Malformed : Read
    }

    /**
     * The vault's own fields, **without `recoveryWrap`**. A write merges these into the raw
     * stored object, or adds a recovery wrap beside them, as the web does. On their own they
     * are not a vault to store over an existing one.
     */
    internal val jsonFields: Map<String, JsonElement>
        get() = mapOf(
            "version" to JsonPrimitive(SCHEMA_VERSION),
            "wrapVersion" to JsonPrimitive(wrapVersion),
            "kekSalt" to JsonPrimitive(kekSalt),
            "wrappedKey" to JsonPrimitive(wrappedKey),
            "wrapIv" to JsonPrimitive(wrapIv),
            "keyCheck" to JsonPrimitive(keyCheck),
            "keyCheckIv" to JsonPrimitive(keyCheckIv),
            "keyCheckVersion" to JsonPrimitive(keyCheckVersion),
            "migratedAt" to JsonPrimitive(migratedAt),
        )

    companion object {
        const val SCHEMA_VERSION = 1

        /** Classifies `user_metadata.vault` as `readVaultMetadata` does. Never throws. */
        fun read(raw: JsonElement?): Read {
            if (raw == null || raw is JsonNull) return Read.Absent
            if (raw !is JsonObject) return Read.Malformed
            if (raw["version"].positiveInteger != SCHEMA_VERSION) return Read.Unsupported
            fun base64(field: String, bytes: Int) = raw[field].stringValue?.takeIf { it.isBase64Of(bytes) }
            return Read.Valid(
                VaultMetadata(
                    wrapVersion = raw["wrapVersion"].positiveInteger ?: return Read.Malformed,
                    kekSalt = base64("kekSalt", Argon2id.SALT_BYTES) ?: return Read.Malformed,
                    wrappedKey = base64("wrappedKey", WRAPPED_KEY_BYTES) ?: return Read.Malformed,
                    wrapIv = base64("wrapIv", AesGcm.IV_BYTES) ?: return Read.Malformed,
                    // The web asks only that it decodes to something.
                    keyCheck = raw["keyCheck"].stringValue?.takeIf { (Base64.decode(it)?.size ?: 0) > 0 } ?: return Read.Malformed,
                    keyCheckIv = base64("keyCheckIv", AesGcm.IV_BYTES) ?: return Read.Malformed,
                    keyCheckVersion = raw["keyCheckVersion"].positiveInteger ?: return Read.Malformed,
                    migratedAt = raw["migratedAt"].stringValue?.takeIf { it.isNotEmpty() } ?: return Read.Malformed,
                    recoveryWrap = (RecoveryWrapMetadata.read(raw["recoveryWrap"]) as? RecoveryWrapMetadata.Read.Valid)?.recoveryWrap,
                ),
            )
        }
    }
}

/** The legacy key-check fields of `user_metadata`. */
internal data class LegacyKeyCheckFields(val keyCheck: String, val keyCheckIv: String, val format: KeyCheckFormat) {
    constructor(sealed: KeyCheck.Sealed) : this(sealed.keyCheck, sealed.keyCheckIv, sealed.format)

    /** Never prints what is stored. */
    override fun toString() = "LegacyKeyCheckFields"

    /** The three fields, as the web writes them. The version is a number. */
    val jsonFields: Map<String, JsonElement>
        get() = mapOf(
            "encryption_key_check" to JsonPrimitive(keyCheck),
            "encryption_key_check_iv" to JsonPrimitive(keyCheckIv),
            "encryption_key_check_version" to JsonPrimitive(format.number),
        )
}

/**
 * The key check a restore path must verify a held key against (`selectKeyCheck`).
 *
 * Every path that brings a key back without the passphrase calls [verifies] before it
 * unlocks, so a key from another account or an earlier state is caught.
 */
class StoredKeyCheck private constructor(
    val source: Source,
    private val keyCheck: String?,
    private val keyCheckIv: String?,
    /** Null when this build does not know the format: refuse. */
    private val format: KeyCheckFormat?,
) {
    enum class Source { VAULT, LEGACY }

    /** Whether [keys] are this account's. False when the key check is missing or unknown too. */
    fun verifies(keys: MasterKey, userId: LowercaseUuid): Boolean {
        if (keyCheck.isNullOrEmpty() || keyCheckIv.isNullOrEmpty() || format == null) return false
        return KeyCheck.verify(keys, keyCheck, keyCheckIv, userId, format)
    }

    companion object {
        /**
         * A migrated account verifies against the vault's key check, always format v2.
         * Anything else, a broken vault included, uses the legacy one.
         */
        fun select(metadata: JsonObject): StoredKeyCheck {
            val read = VaultMetadata.read(metadata["vault"])
            if (read is VaultMetadata.Read.Valid) {
                val vault = read.vault
                return StoredKeyCheck(Source.VAULT, vault.keyCheck, vault.keyCheckIv, KeyCheckFormat.ofVaultKeyCheck(vault.keyCheckVersion))
            }
            return StoredKeyCheck(
                Source.LEGACY,
                metadata["encryption_key_check"].stringValue,
                metadata["encryption_key_check_iv"].stringValue,
                KeyCheckFormat.ofLegacyKeyCheck(metadata["encryption_key_check_version"]),
            )
        }
    }
}
