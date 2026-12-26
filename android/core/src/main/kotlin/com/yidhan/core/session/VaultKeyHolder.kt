package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey

/** The open vault's keys and whose they are, as [VaultKeyHolder.held] gives them. */
class HeldKeys(val keys: MasterKey, val userId: LowercaseUuid)

/**
 * The open vault's keys for one signed-in user, in memory only. Nothing here is written to
 * disk, to a preference or to an activity's saved state. Lock, auto-lock and sign-out all end
 * in [clear], which zeroes the key: a reference handed out earlier then opens nothing.
 *
 * Only [AppSession] fills and clears it, on the session's thread. Read it there too.
 */
class VaultKeyHolder internal constructor() {
    var keys: MasterKey? = null
        private set
    var userId: LowercaseUuid? = null
        private set

    /** The keys and their user together, or null when there are none. */
    val held: HeldKeys?
        get() = keys?.let { keys -> userId?.let { HeldKeys(keys, it) } }

    private val beforeClear = mutableListOf<() -> Unit>()

    /**
     * Runs [action] before each lock or sign-out that wipes a held key, while the key still
     * works: an open note saves itself here. Close the result to stop.
     */
    fun observeBeforeClear(action: () -> Unit): AutoCloseable {
        // An object of its own, so the same action observed twice is removed once.
        val entry = { action() }
        beforeClear += entry
        return AutoCloseable { beforeClear.removeAll { it === entry } }
    }

    /** What was read with the keys goes with them, in the same call (`Library`). */
    internal var onCleared: () -> Unit = {}

    /** Takes [keys] over. */
    internal fun hold(keys: MasterKey, userId: LowercaseUuid) {
        clear()
        this.keys = keys
        this.userId = userId
    }

    internal fun clear() {
        try {
            if (keys != null) beforeClear.toList().forEach { it() }
        } finally {
            keys?.wipe()
            keys = null
            userId = null
            onCleared()
        }
    }
}
