package com.yidhan.core.crypto

/**
 * Argon2id cost, named as the web names it (`ARGON2_PARAMS` in `src/lib/encryption.ts`).
 * Memory is in KiB, the unit the web and the backup file use. Parallelism is always 1.
 */
data class Argon2Parameters(val iterations: Int, val memoryKiB: Int) {
    companion object {
        /** What every account key uses. Changing it makes every stored key underivable. */
        val ACCOUNT = Argon2Parameters(iterations = 3, memoryKiB = 65_536)
    }
}

class Argon2Exception(val reason: Reason, cause: Throwable? = null) : Exception(reason.name, cause) {
    enum class Reason {
        /** The web's hash-wasm refuses an empty password, so this does too. */
        EMPTY_PASSPHRASE,
        INVALID_SALT_LENGTH,
        INVALID_OUTPUT_LENGTH,
        INVALID_PARAMETERS,

        /** The library failed or could not get the memory. Not a wrong passphrase. */
        DERIVATION_FAILED,
    }
}

/**
 * The library that computes Argon2id, version 0x13, one lane, no secret and no associated
 * data. Inputs are already checked. An engine must not keep or change [passphrase], and
 * should zero its working memory.
 *
 * An interface because `core` is plain JVM and the phone's engine is native code.
 */
fun interface Argon2Engine {
    fun derive(passphrase: ByteArray, salt: ByteArray, parameters: Argon2Parameters, outputBytes: Int): ByteArray
}

/** Argon2id over a passphrase's UTF-8 bytes, with the checks every engine needs. */
class Argon2id(private val engine: Argon2Engine) {
    fun derive(
        passphrase: PassphraseBytes,
        salt: ByteArray,
        outputBytes: Int,
        parameters: Argon2Parameters = Argon2Parameters.ACCOUNT,
    ): SecureBytes {
        if (passphrase.isEmpty) throw Argon2Exception(Argon2Exception.Reason.EMPTY_PASSPHRASE)
        if (salt.size != SALT_BYTES) throw Argon2Exception(Argon2Exception.Reason.INVALID_SALT_LENGTH)
        if (outputBytes < MIN_OUTPUT_BYTES) throw Argon2Exception(Argon2Exception.Reason.INVALID_OUTPUT_LENGTH)
        if (parameters.iterations < 1 || parameters.memoryKiB !in MIN_MEMORY_KIB..MAX_MEMORY_KIB) {
            throw Argon2Exception(Argon2Exception.Reason.INVALID_PARAMETERS)
        }
        // The engine gets its own copy, so a long derivation does not hold the lock that
        // wipe() needs. The copy is zeroed as soon as it returns.
        val bytes = passphrase.storage.withBytes { it.copyOf() }
        val output = try {
            engine.derive(bytes, salt, parameters, outputBytes)
        } catch (error: Exception) {
            throw Argon2Exception(Argon2Exception.Reason.DERIVATION_FAILED, error)
        } catch (error: OutOfMemoryError) {
            throw Argon2Exception(Argon2Exception.Reason.DERIVATION_FAILED, error)
        } finally {
            bytes.fill(0)
        }
        if (output.size != outputBytes) {
            output.fill(0)
            throw Argon2Exception(Argon2Exception.Reason.DERIVATION_FAILED)
        }
        return SecureBytes.owning(output)
    }

    companion object {
        const val SALT_BYTES = 16
        const val MIN_OUTPUT_BYTES = 16
        private const val MIN_MEMORY_KIB = 8

        /** 2 GiB less one KiB: the most whose byte count fits an `Int`. */
        private const val MAX_MEMORY_KIB = Int.MAX_VALUE / 1024
    }
}
