package com.yidhan.core.store

import com.yidhan.core.crypto.LowercaseUuid

/**
 * The one account this build may edit with, from a build setting (`docs/setup/android-build.md`,
 * "The test account"). Empty in the repo and in CI. It never comes from the server.
 */
class TestAccountSetting(val userId: LowercaseUuid?) {
    companion object {
        /** An empty value, and anything that is not a UUID, means no test account. */
        fun of(buildSetting: String) = TestAccountSetting(LowercaseUuid.parse(buildSetting.trim()))
    }
}

/**
 * Whether a signed-in user may edit notes in this build. This is the one check: the app asks
 * it to choose between the editor and the reader, and the local store asks it again on opening
 * and before every write, so a mistake in a screen cannot write.
 */
object EditingPermission {
    /**
     * **The editing switch.** Off: only the test account edits. The owner turns it on after the
     * two-device test (plan session K5-5). `EditingPermissionTest` pins it.
     */
    val realAccountsMayEdit: Boolean = false

    fun allowsEditing(userId: LowercaseUuid?, testAccount: TestAccountSetting): Boolean =
        userId != null && (realAccountsMayEdit || userId == testAccount.userId)
}
