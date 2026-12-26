package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey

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

    /** What was read with the keys goes with them, in the same call (`Library`). */
    internal var onCleared: () -> Unit = {}

    /** Takes [keys] over. */
    internal fun hold(keys: MasterKey, userId: LowercaseUuid) {
        clear()
        this.keys = keys
        this.userId = userId
    }

    internal fun clear() {
        keys?.wipe()
        keys = null
        userId = null
        onCleared()
    }
}
