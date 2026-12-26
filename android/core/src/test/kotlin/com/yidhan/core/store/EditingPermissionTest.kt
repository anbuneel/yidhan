package com.yidhan.core.store

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class EditingPermissionTest {
    /** Turning it on is the owner's decision (plan session K5-5), and a deliberate change here too. */
    @Test
    fun `the editing switch is off`() = assertFalse(EditingPermission.realAccountsMayEdit)

    @Test
    fun `only the test account edits`() {
        val setting = TestAccountSetting.of(" ${ownUser.value.uppercase()} ")
        assertTrue(EditingPermission.allowsEditing(ownUser, setting))
        assertFalse(EditingPermission.allowsEditing(stranger, setting))
        assertFalse(EditingPermission.allowsEditing(null, setting))
    }

    @Test
    fun `with no test account, or a bad value, nobody edits`() {
        for (value in listOf("", " ", "\$(YIDHAN_TEST_ACCOUNT_USER_ID)", "not-a-uuid", "${ownUser.value},${stranger.value}")) {
            val setting = TestAccountSetting.of(value)
            for (user in listOf(ownUser, stranger, null)) assertFalse(EditingPermission.allowsEditing(user, setting), value)
        }
    }
}
