package com.yidhan.core.crypto

import java.security.MessageDigest

/** Key memory was used after it was wiped on lock, sign-out or discard. Unlock again. */
class KeyWipedException : IllegalStateException("The key was wiped")

/**
 * Key bytes in one array that [wipe] zeroes. After a wipe every read throws
 * [KeyWipedException].
 *
 * What this cannot do, on the JVM and on Android:
 * - Nothing wipes a value that is dropped without [wipe]. There is no `deinit` as in Swift:
 *   the holder must call it, in a `finally` or through [use].
 * - The garbage collector may move an array and leave the old bytes behind until that memory
 *   is reused.
 * - `SecretKeySpec` makes its own copy of a key. It is made inside one call and dropped.
 *
 * Thread-safe: a wipe on one thread waits for a read on another.
 */
class SecureBytes private constructor(private val bytes: ByteArray) : AutoCloseable {
    private var wiped = false

    val size: Int get() = bytes.size

    val isWiped: Boolean @Synchronized get() = wiped

    /** Zeroes the bytes. Safe to call more than once. */
    @Synchronized
    fun wipe() {
        bytes.fill(0)
        wiped = true
    }

    override fun close() = wipe()

    /**
     * Runs [body] on the array itself, not a copy. Do not keep it, change it or return it.
     * Throws [KeyWipedException] after a wipe.
     */
    @Synchronized
    fun <R> withBytes(body: (ByteArray) -> R): R {
        if (wiped) throw KeyWipedException()
        return body(bytes)
    }

    /** A second array with the same bytes, wiped on its own. */
    fun copy(): SecureBytes = withBytes { copying(it) }

    /** Compares in constant time. False when either side is wiped or the lengths differ. */
    fun contentEquals(other: SecureBytes): Boolean {
        // Copied first, so this never holds two locks: a.contentEquals(b) and
        // b.contentEquals(a) on two threads would otherwise deadlock.
        val theirs = try {
            other.copy()
        } catch (_: KeyWipedException) {
            return false
        }
        return theirs.use {
            try {
                withBytes { mine -> MessageDigest.isEqual(mine, theirs.bytes) }
            } catch (_: KeyWipedException) {
                false
            }
        }
    }

    /** Tests only: the array whether or not it is wiped, to show that a wipe zeroes it. */
    internal fun rawForTesting(): ByteArray = bytes

    override fun toString() = "SecureBytes(size=$size)"

    companion object {
        /** Copies [source]. The caller still owns it and should zero it. */
        fun copying(source: ByteArray) = SecureBytes(source.copyOf())

        /** Takes [source] over: [wipe] zeroes that array. The caller must not use it again. */
        fun owning(source: ByteArray) = SecureBytes(source)
    }
}
