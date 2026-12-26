package com.yidhan.app.crypto

import com.lambdapioneer.argon2kt.Argon2Kt
import com.lambdapioneer.argon2kt.Argon2Mode
import com.lambdapioneer.argon2kt.Argon2Version
import com.yidhan.core.crypto.Argon2Engine
import com.yidhan.core.crypto.Argon2Parameters
import com.yidhan.core.crypto.Argon2SelfCheck
import java.nio.ByteBuffer

/**
 * Argon2id in the reference C code, through argon2kt. The app's only engine: a pure JVM one
 * took twice as long, and 64 MiB of the app's Java heap (`DECISIONS.md`, 2026-12-25).
 *
 * Making one loads the native library, so make it off the main thread and keep it. Before its
 * first derivation in a process the library must give one known answer; see [Argon2SelfCheck].
 */
class NativeArgon2(private val selfCheck: Argon2SelfCheck = processCheck) : Argon2Engine {
    private val argon2 = Argon2Kt()

    override fun derive(
        passphrase: ByteArray,
        salt: ByteArray,
        parameters: Argon2Parameters,
        outputBytes: Int,
    ): ByteArray {
        selfCheck.require(::hash)
        return hash(passphrase, salt, parameters, outputBytes)
    }

    private fun hash(passphrase: ByteArray, salt: ByteArray, parameters: Argon2Parameters, outputBytes: Int): ByteArray {
        // Every argument is written out, so argon2kt's own defaults never apply. Memory is in
        // KiB there too. It wipes its copy of the passphrase itself.
        val result = argon2.hash(
            mode = Argon2Mode.ARGON2_ID,
            password = passphrase,
            salt = salt,
            tCostInIterations = parameters.iterations,
            mCostInKibibyte = parameters.memoryKiB,
            parallelism = 1,
            hashLengthInBytes = outputBytes,
            version = Argon2Version.V13,
        )
        try {
            return result.rawHashAsByteArray()
        } finally {
            // Both buffers hold the key: the second is the hash again as text.
            result.rawHash.zero()
            result.encodedOutput.zero()
        }
    }

    private fun ByteBuffer.zero() {
        for (index in 0 until capacity()) put(index, 0)
    }

    private companion object {
        val processCheck = Argon2SelfCheck()
    }
}
