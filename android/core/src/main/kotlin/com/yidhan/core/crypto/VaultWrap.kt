package com.yidhan.core.crypto

import java.security.GeneralSecurityException

/**
 * The wrap did not open: a wrong KEK, user or version, or changed bytes. The caller cannot
 * tell which, as on the web.
 */
class VaultUnwrapException : GeneralSecurityException("Vault key did not unwrap")

/**
 * `wrap(KEK, K)`: the 64-byte `K` under AES-256-GCM, AAD `vault:<userId>:<wrapVersion>`
 * (`wrapMasterKey` and `unwrapMasterKey` in `src/lib/vaultKey.ts`). Only the two primitives:
 * reading the vault and the unlock procedure are in `core/vault`.
 */
object VaultWrap {
    data class Wrapped(
        /** Base64 of `ciphertext || tag`: 80 bytes. */
        val wrappedKey: String,
        /** Base64 of the 12-byte IV. */
        val wrapIv: String,
    ) {
        /** Never prints what is stored. */
        override fun toString() = "VaultWrap.Wrapped"
    }

    /** Throws [KeyWipedException] for a wiped key. */
    fun wrap(master: MasterKey, kek: SecureBytes, userId: LowercaseUuid, wrapVersion: Int): Wrapped =
        wrap(master, kek, userId, wrapVersion, AesGcm.randomIv())

    /** Not public: only tests and the vector writer choose an IV. */
    internal fun wrap(
        master: MasterKey,
        kek: SecureBytes,
        userId: LowercaseUuid,
        wrapVersion: Int,
        iv: ByteArray,
    ): Wrapped {
        require(wrapVersion >= 1) { "wrapVersion starts at 1" }
        val aad = aad(userId, wrapVersion)
        val sealed = master.withBytes { k -> kek.withBytes { AesGcm.seal(k, it, iv, aad) } }
        return Wrapped(wrappedKey = Base64.encode(sealed), wrapIv = Base64.encode(iv))
    }

    /** Throws [VaultUnwrapException] for every way a wrap can fail to open. */
    fun unwrap(
        wrappedKey: String,
        wrapIv: String,
        wrapVersion: Int,
        kek: SecureBytes,
        userId: LowercaseUuid,
    ): MasterKey {
        if (wrapVersion < 1) throw VaultUnwrapException()
        val sealed = Base64.decode(wrappedKey) ?: throw VaultUnwrapException()
        val iv = Base64.decode(wrapIv) ?: throw VaultUnwrapException()
        val opened = try {
            kek.withBytes { AesGcm.open(sealed, it, iv, aad(userId, wrapVersion)) }
        } catch (_: GeneralSecurityException) {
            throw VaultUnwrapException()
        }
        if (opened.size != MasterKey.BYTES) {
            opened.fill(0)
            throw VaultUnwrapException()
        }
        return MasterKey.owning(SecureBytes.owning(opened))
    }

    internal fun aad(userId: LowercaseUuid, wrapVersion: Int): ByteArray =
        "vault:${userId.value}:$wrapVersion".encodeToByteArray()
}
