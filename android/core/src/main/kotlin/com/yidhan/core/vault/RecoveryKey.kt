package com.yidhan.core.vault

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.SecureBytes
import java.security.GeneralSecurityException
import java.time.Clock
import kotlinx.serialization.json.JsonElement

/**
 * A recovery key: 32 random bytes that are an AES-256-GCM key as they are, with no Argon2id
 * in front (`src/lib/recoveryKey.ts`, `src/lib/recoveryKeyFormat.ts`).
 *
 * It is shown once as text and never stored, sent or logged. Only the wrap it makes,
 * `vault.recoveryWrap`, is written. The holder must [wipe] it. The text is a `String` and
 * cannot be zeroed.
 */
class RecoveryKey private constructor(private val storage: SecureBytes) : AutoCloseable {
    val isWiped: Boolean get() = storage.isWiped

    /** Zeroes the key. Its text reads as empty after. */
    fun wipe() = storage.wipe()

    override fun close() = wipe()

    /**
     * RFC 4648 base32 without padding, in groups of four joined by hyphens: `ABCD-EFGH-…`,
     * 13 groups. Empty after a wipe.
     */
    val text: String
        get() = if (isWiped) "" else format(storage)

    internal fun copy() = RecoveryKey(storage.copy())

    internal fun <R> withBytes(body: (ByteArray) -> R): R = storage.withBytes(body)

    override fun toString() = "RecoveryKey"

    companion object {
        const val BYTES = 32

        /** ceil(256 / 5). The last character carries one bit of key and four zero bits. */
        private const val CHARACTERS = 52
        private const val GROUP = 4
        private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

        internal fun generate(random: VaultRandom) = owning(random.bytes(BYTES))

        /** Takes [bytes] over, as [SecureBytes.owning] does. */
        internal fun owning(bytes: ByteArray): RecoveryKey {
            require(bytes.size == BYTES) { "A recovery key is $BYTES bytes" }
            return RecoveryKey(SecureBytes.owning(bytes))
        }

        /**
         * Reads a typed or pasted key as `parseRecoveryKey` does. Case, whitespace and
         * hyphens do not matter, and `0`, `1`, `8` are read as `O`, `I`, `B`. Null for
         * anything that is not exactly one 32-byte key.
         *
         * The format has no checksum, only the last character's four spare bits, which must
         * be zero. Most typos parse as a different key, and that key does not open the vault.
         */
        fun parse(text: String): RecoveryKey? {
            // uppercase() does not follow the phone's language, as toUpperCase does not.
            val cleaned = text.uppercase().filterNot(::isIgnored)
            if (cleaned.length != CHARACTERS) return null

            val out = ByteArray(BYTES)
            var written = 0
            var buffer = 0
            var bits = 0
            for (char in cleaned) {
                val letter = when (char) {
                    '0' -> 'O'
                    '1' -> 'I'
                    '8' -> 'B'
                    else -> char
                }
                val value = ALPHABET.indexOf(letter)
                if (value < 0) {
                    out.fill(0)
                    return null
                }
                buffer = ((buffer shl 5) or value) and 0xFFF
                bits += 5
                if (bits >= 8) {
                    bits -= 8
                    out[written++] = (buffer ushr bits).toByte()
                }
            }
            // 52 characters hold 260 bits: 256 of key and four that must be zero.
            if (buffer and ((1 shl bits) - 1) != 0) {
                out.fill(0)
                return null
            }
            return owning(out)
        }

        /** Whether two typed keys are the same key. False when either does not parse. */
        fun textsMatch(first: String, second: String): Boolean {
            val left = parse(first) ?: return false
            return left.use {
                val right = parse(second) ?: return false
                right.use { left.storage.contentEquals(right.storage) }
            }
        }

        private fun format(storage: SecureBytes): String = storage.withBytes { bytes ->
            buildString(CHARACTERS + CHARACTERS / GROUP) {
                var characters = 0
                var buffer = 0
                var bits = 0
                fun write(value: Int) {
                    if (characters > 0 && characters % GROUP == 0) append('-')
                    append(ALPHABET[value and 31])
                    characters++
                }
                for (byte in bytes) {
                    buffer = ((buffer shl 8) or (byte.toInt() and 0xFF)) and 0xFFF
                    bits += 8
                    while (bits >= 5) {
                        bits -= 5
                        write(buffer ushr bits)
                    }
                }
                if (bits > 0) write(buffer shl (5 - bits))
            }
        }

        /**
         * The web strips `/[\s-]+/g`: ECMAScript whitespace and the ASCII hyphen. Kotlin's
         * `isWhitespace` is another set. An en dash is not a hyphen and is refused.
         */
        private fun isIgnored(char: Char): Boolean = when (char) {
            '-', in '\u0009'..'\u000D', ' ', '\u00A0', '\u1680', in '\u2000'..'\u200A',
            '\u2028', '\u2029', '\u202F', '\u205F', '\u3000', '\uFEFF',
            -> true
            else -> false
        }
    }
}

/**
 * `wrap(RK, K)`: the 64-byte `K` under AES-256-GCM with the recovery key as the key and AAD
 * `vault-recovery:<userId>:<recoveryVersion>`.
 *
 * The AAD prefix is not the passphrase wrap's, so neither wrap can stand in for the other.
 */
internal object RecoveryWrap {
    fun wrap(
        master: MasterKey,
        recoveryKey: RecoveryKey,
        userId: LowercaseUuid,
        recoveryVersion: Int,
        clock: Clock,
        random: VaultRandom,
    ): RecoveryWrapMetadata {
        require(recoveryVersion >= 1) { "recoveryVersion starts at 1" }
        val iv = random.bytes(AesGcm.IV_BYTES)
        val aad = aad(userId, recoveryVersion)
        val sealed = master.withBytes { k -> recoveryKey.withBytes { AesGcm.seal(k, it, iv, aad) } }
        return RecoveryWrapMetadata(recoveryVersion, Base64.encode(sealed), Base64.encode(iv), clock.isoNow())
    }

    /** [wrap], and a check that it opens again with this key to this `K` before anyone writes it. */
    fun wrapChecked(
        master: MasterKey,
        recoveryKey: RecoveryKey,
        userId: LowercaseUuid,
        recoveryVersion: Int,
        clock: Clock,
        random: VaultRandom,
    ): RecoveryWrapMetadata {
        val wrap = wrap(master, recoveryKey, userId, recoveryVersion, clock, random)
        val opens = unwrap(wrap, recoveryKey, userId)?.use { it.sameKeyAs(master) } ?: false
        if (!opens) throw VaultProcedureException(VaultProcedureException.Reason.SELF_CHECK_FAILED)
        return wrap
    }

    /** Null on a wrong key, wrong user, wrong version or changed bytes. */
    fun unwrap(wrap: RecoveryWrapMetadata, recoveryKey: RecoveryKey, userId: LowercaseUuid): MasterKey? {
        val sealed = Base64.decode(wrap.wrappedKey) ?: return null
        val iv = Base64.decode(wrap.wrapIv) ?: return null
        val opened = try {
            recoveryKey.withBytes { AesGcm.open(sealed, it, iv, aad(userId, wrap.recoveryVersion)) }
        } catch (_: GeneralSecurityException) {
            return null
        }
        if (opened.size != MasterKey.BYTES) {
            opened.fill(0)
            return null
        }
        return MasterKey.owning(SecureBytes.owning(opened))
    }

    private fun aad(userId: LowercaseUuid, recoveryVersion: Int): ByteArray =
        "vault-recovery:${userId.value}:$recoveryVersion".encodeToByteArray()
}

/** The stored vault with only `recoveryWrap` replaced: every other field stays as it is. */
internal fun Map<String, JsonElement>.withRecoveryWrap(wrap: RecoveryWrapMetadata): Map<String, JsonElement> =
    this + ("recoveryWrap" to wrap.toJson())
