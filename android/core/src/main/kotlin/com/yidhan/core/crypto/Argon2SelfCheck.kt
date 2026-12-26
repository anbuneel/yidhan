package com.yidhan.core.crypto

/**
 * One known answer an engine must give before it derives a real key. A wrong key here is an
 * account nobody can open: a new vault would be sealed under it, and every right passphrase
 * would read as wrong.
 *
 * Keep one for the process. The answer is worked out once, before the first real derivation.
 * A mismatch is remembered and refuses every derivation after it. An engine that throws, for
 * lack of memory say, has given no answer and is asked again.
 *
 * It uses the account's three passes and 64 bytes over 1 MiB, a 64th of the memory, so it adds
 * about a 64th of one derivation. The full cost is checked on an emulator (`NativeArgon2Test`).
 */
class Argon2SelfCheck(expected: String = EXPECTED) {
    private val expected = checkNotNull(Base64.decode(expected))
    private var answeredRight: Boolean? = null

    /** Throws [IllegalStateException] when [engine] is wrong. [Argon2id] reports it as a failed derivation. */
    @Synchronized
    fun require(engine: Argon2Engine) {
        val right = answeredRight ?: engine.derive(PASSPHRASE.encodeToByteArray(), SALT.copyOf(), PARAMETERS, MasterKey.BYTES)
            .contentEquals(expected).also { answeredRight = it }
        check(right) { "Argon2id gave a wrong answer" }
    }

    companion object {
        const val PASSPHRASE = "yidhan argon2id self-check"
        val PARAMETERS = Argon2Parameters(iterations = 3, memoryKiB = 1024)
        private val SALT = ByteArray(Argon2id.SALT_BYTES) { it.toByte() }

        /** From hash-wasm, the web's library. `Argon2SelfCheckTest` works it out again with Bouncy Castle. */
        private const val EXPECTED = "m1pAjW5Z14PboGoCIV+61hln3SpYC6Vj2FLguUkc29gKsQ8LbZToCCAnfiQZflak4bYHGNGtb7D2Of4+DU8hlw=="
    }
}
