package com.yidhan.core.crypto

/**
 * `K`: the 64 bytes every note in an account is encrypted and hashed with. The first 32 are
 * the AES-256-GCM key, the last 32 the HMAC-SHA-256 key.
 *
 * Call [wipe] on lock and sign-out. After that the key decrypts nothing: every use throws
 * [KeyWipedException]. A holder that outlives one call keeps its
 * own [copy], so wiping one never wipes another's.
 */
class MasterKey private constructor(private val storage: SecureBytes) : AutoCloseable {
    val isWiped: Boolean get() = storage.isWiped

    fun wipe() = storage.wipe()

    override fun close() = wipe()

    /** The AES half, zeroed when [body] returns. Notes and key checks are encrypted under it. */
    internal fun <R> withEncryptionKey(body: (ByteArray) -> R): R = withHalf(0, body)

    /** The HMAC half, zeroed when [body] returns. Content hashes are made with it. */
    internal fun <R> withHashKey(body: (ByteArray) -> R): R = withHalf(HALF, body)

    /** All 64 bytes, for wrapping `K`. The same rules as [SecureBytes.withBytes]. */
    internal fun <R> withBytes(body: (ByteArray) -> R): R = storage.withBytes(body)

    fun copy(): MasterKey = MasterKey(storage.copy())

    /** Constant time. False when either key is wiped. */
    fun sameKeyAs(other: MasterKey): Boolean = storage.contentEquals(other.storage)

    /** Tests only: the storage, to show that a wipe zeroes it. */
    internal fun rawForTesting(): ByteArray = storage.rawForTesting()

    override fun toString() = "MasterKey"

    /**
     * [body] runs on a copy, so a wipe does not wait for it. A key wiped meanwhile throws
     * [KeyWipedException] and the result is dropped: what was read must not outlive a lock.
     */
    private fun <R> withHalf(from: Int, body: (ByteArray) -> R): R {
        val half = storage.withBytes { it.copyOfRange(from, from + HALF) }
        val result = try {
            body(half)
        } finally {
            half.fill(0)
        }
        if (isWiped) throw KeyWipedException()
        return result
    }

    companion object {
        const val BYTES = 64
        private const val HALF = BYTES / 2

        /** Takes [storage] over. Wipes it and throws when it is not 64 bytes. */
        internal fun owning(storage: SecureBytes): MasterKey {
            if (storage.size != BYTES) {
                storage.wipe()
                throw IllegalArgumentException("A master key is $BYTES bytes")
            }
            return MasterKey(storage)
        }
    }
}

/**
 * A passphrase as UTF-8 bytes this library zeroes. Made once, where the passphrase enters,
 * and wiped by the caller when the procedure ends.
 *
 * The bytes are the text exactly as typed: no trim and no Unicode normalisation, because the
 * web does neither. Half an emoji (an unpaired surrogate) becomes U+FFFD, as the browser's
 * `TextEncoder` writes it. `String.toByteArray` would write `?` and derive another key.
 */
class PassphraseBytes private constructor(internal val storage: SecureBytes) : AutoCloseable {
    /** Reads [text]. Zeroing it is the caller's job; a `String` cannot be zeroed. */
    constructor(text: CharArray) : this(SecureBytes.owning(utf8(text.size) { text[it] }))

    constructor(text: String) : this(SecureBytes.owning(utf8(text.length) { text[it] }))

    internal val isEmpty: Boolean get() = storage.size == 0

    /** A second copy, wiped on its own. */
    internal fun copy() = PassphraseBytes(storage.copy())

    fun wipe() = storage.wipe()

    override fun close() = wipe()

    override fun toString() = "PassphraseBytes"

    private companion object {
        const val REPLACEMENT = 0xFFFD

        /** Two passes, so the passphrase is written once into one array of the right size. */
        inline fun utf8(length: Int, charAt: (Int) -> Char): ByteArray {
            var size = 0
            forEachCodePoint(length, charAt) { size += utf8Size(it) }
            val out = ByteArray(size)
            var at = 0
            forEachCodePoint(length, charAt) { point ->
                val extra = utf8Size(point) - 1
                out[at++] = when (extra) {
                    0 -> point
                    1 -> 0xC0 or (point shr 6)
                    2 -> 0xE0 or (point shr 12)
                    else -> 0xF0 or (point shr 18)
                }.toByte()
                for (shift in extra - 1 downTo 0) out[at++] = (0x80 or ((point shr (6 * shift)) and 0x3F)).toByte()
            }
            return out
        }

        inline fun forEachCodePoint(length: Int, charAt: (Int) -> Char, action: (Int) -> Unit) {
            var index = 0
            while (index < length) {
                val char = charAt(index++)
                action(
                    when {
                        !char.isSurrogate() -> char.code
                        char.isHighSurrogate() && index < length && charAt(index).isLowSurrogate() ->
                            Character.toCodePoint(char, charAt(index++))
                        else -> REPLACEMENT
                    },
                )
            }
        }

        fun utf8Size(point: Int) = when {
            point < 0x80 -> 1
            point < 0x800 -> 2
            point < 0x10000 -> 3
            else -> 4
        }
    }
}

/**
 * Keys from a passphrase (`deriveKeys` in `src/lib/encryption.ts`, `deriveKek` in
 * `src/lib/vaultKey.ts`). Each call runs Argon2id over 64 MiB: call it off the main thread.
 */
class KeyDerivation(engine: Argon2Engine) {
    private val argon2id = Argon2id(engine)

    /** The legacy derivation over `encryption_salt`. Its 64 bytes are `K`. */
    fun legacyMasterKey(passphrase: PassphraseBytes, salt: ByteArray): MasterKey =
        MasterKey.owning(argon2id.derive(passphrase, salt, MasterKey.BYTES))

    /** The key-encryption key over `kekSalt`, 32 bytes. It wraps `K` and nothing else. */
    fun keyEncryptionKey(passphrase: PassphraseBytes, kekSalt: ByteArray): SecureBytes =
        argon2id.derive(passphrase, kekSalt, AesGcm.KEY_BYTES)
}
