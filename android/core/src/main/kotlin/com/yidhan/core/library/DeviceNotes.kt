package com.yidhan.core.library

import com.yidhan.core.crypto.LowercaseUuid

/**
 * The notes stored on this device, for an account that may edit
 * ([com.yidhan.core.store.EditingPermission]). For any other account the library reads the server,
 * and nothing is stored.
 *
 * [Library] calls it, on the session's thread. Only [notes], [hasAll] and [isRefused] may run on any other.
 */
interface DeviceNotes {
    /** Whether [userId]'s library is read from this device. Asked first: nothing is opened for anyone else. */
    fun holds(userId: LowercaseUuid): Boolean

    /** All of [userId]'s notes as they are here, unsent words included. Opens the store the first time. */
    suspend fun notes(userId: LowercaseUuid): PulledRows

    /** Whether this device has once had every note. Until then no notes means that they are not here yet. */
    suspend fun hasAll(userId: LowercaseUuid): Boolean

    /**
     * The server sent a row that is unsafe, and no pull has ended well since. Then nothing here is shown.
     * It outlasts a lock and the end of the app.
     */
    suspend fun isRefused(userId: LowercaseUuid): Boolean

    /** As [notes] for one note, once that has opened the store. With no note when it is not here, or in the trash. */
    fun note(id: LowercaseUuid): PulledRows

    /** Every tag here, also one that no note has. As [note], once [notes] has opened the store. */
    fun tags(): List<ServerTagRow>

    /**
     * Pulls, then sends what waits. Returns why it could not, or null. What it did store is in
     * [notes] either way. Throws [com.yidhan.core.session.AuthGatewayException] when the server has
     * ended the session.
     */
    suspend fun sync(userId: LowercaseUuid): LibraryFailure?

    /** The vault has locked: stop, and drop every decrypted word. */
    fun cleared()
}
