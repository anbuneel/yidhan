package com.yidhan.core.biometric

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey

/** What this phone has. Android does not say which one a prompt will ask for. */
enum class BiometricKind(internal val words: String) {
    FINGERPRINT("your fingerprint"),
    FACE("your face"),
    EITHER("your fingerprint or face"),
}

enum class BiometricAvailability {
    AVAILABLE,

    /** The phone can, but no fingerprint or face is set up. */
    NOT_ENROLLED,

    /** No strong biometric hardware, or none that works right now. */
    UNAVAILABLE,
}

/** Why a prompt ended without a match. A finger that did not match does not end it. */
enum class BiometricStop {
    /** By the reader, by Android, or because the app was not in front. */
    CANCELLED,

    /** Too many tries that did not match. */
    LOCKED_OUT,
    FAILED,
}

/** What reading the stored key gave. */
sealed interface BiometricRead {
    /** The caller owns [keys]. */
    class Opened(val keys: MasterKey, val info: BiometricItemInfo) : BiometricRead

    /** The item is still good. */
    data class Stopped(val why: BiometricStop) : BiometricRead

    /**
     * The item opens nothing any more: a fingerprint or face was added, or all were removed, and
     * Android destroyed the key. No prompt can bring it back.
     */
    data object Gone : BiometricRead
}

/**
 * The phone's store for `K` behind a fingerprint or face. The app implements it with the Android
 * Keystore; tests use a fake. It holds at most one item: a sign-out deletes it, so there is never
 * a second account's.
 *
 * Called on the session's thread. The two that show a prompt suspend; the others are quick.
 */
interface BiometricStore {
    val kind: BiometricKind

    fun availability(): BiometricAvailability

    /** Whether an item for [userId] is stored, which is also whether the reader turned this on. */
    fun hasItem(userId: LowercaseUuid): Boolean

    /**
     * Shows the prompt, then wraps [keys] and stores them in place of any other item. Null when
     * stored. Asks [mayStore] after the prompt, with no wait between the answer and the store; on
     * a no it stores nothing. Leaves nothing behind when it does not store.
     */
    suspend fun store(keys: MasterKey, info: BiometricItemInfo, mayStore: () -> Boolean): BiometricStop?

    /** Shows the prompt, then opens the item of [userId]. */
    suspend fun read(userId: LowercaseUuid): BiometricRead

    /** Deletes the item and its hardware key. Either one alone opens nothing. */
    fun delete()

    /** Whether the reader has answered "Use your fingerprint next time?" with no. Holds no key. */
    fun hasDeclined(userId: LowercaseUuid): Boolean

    fun setDeclined(userId: LowercaseUuid, declined: Boolean)
}
