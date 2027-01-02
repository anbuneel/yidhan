package com.yidhan.core.session

import com.yidhan.core.crypto.hex
import com.yidhan.core.session.RecoveryKitState.Step
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.settings.AppSettings
import com.yidhan.core.settings.SettingsStorage
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.json
import com.yidhan.core.vault.vault
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.withVaultField
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive

/** Making and replacing a recovery key in the open app (`RecoveryKitSessionTests.swift`). */
class RecoveryKitFlowTest {
    private val offline get() = AuthGatewayException(AuthGatewayException.Reason.NETWORK)
    private val theirs: JsonElement get() = webAccount("migrated-with-recovery-wrap").metadata.vault.getValue("recoveryWrap")

    private fun kitTest(account: AccountVector = migrated, body: suspend SessionHarness.() -> Unit) = sessionTest(account) {
        unlocked(account)
        settled()
        assertEquals(Screen.UNLOCKED, screen)
        body()
    }

    private val SessionHarness.flow get() = session.recoveryKit
    private val SessionHarness.kit get() = flow.state.value
    private val SessionHarness.store get() = gateway.store(migrated.name)

    private fun SessionHarness.setWrap(wrap: JsonElement?) {
        store.metadata = store.metadata.withVaultField("recoveryWrap", wrap)
    }

    /** Up to the key typed back. Returns the key. */
    private suspend fun SessionHarness.toConfirm(): String {
        flow.open(fromSettings = true).join()
        val key = assertNotNull(kit.recoveryKey, kit.error)
        flow.keySaved()
        assertEquals(Step.CONFIRM, kit.step)
        return key
    }

    private suspend fun SessionHarness.make() = toConfirm().also {
        flow.save(it).join()
        assertNull(kit.step, kit.error)
    }

    private fun SessionHarness.assertClosed(message: String? = null) {
        assertEquals(RecoveryKitState(), kit, message)
        assertNull(flow.kit, message)
    }

    private suspend fun SessionHarness.opensWith(key: String): Boolean {
        val master = heldKeys?.hex()
        session.lock()
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(key).join()
        val opened = session.recovery?.keys?.master?.hex()
        if (master != null && opened != null) assertEquals(master, opened)
        return opened != null
    }

    // Where it should not fire

    @Test
    fun `it opens nowhere but in the open library`() {
        for (name in listOf("migrated", "no-salt")) sessionTest(webAccount(name)) {
            flow.open(fromSettings = true).join()
            assertClosed("signed out")
            signedIn(webAccount(name))
            flow.open(fromSettings = false).join()
            assertClosed("$screen")
            assertEquals(emptyList(), gateway.writes)
        }
    }

    @Test
    fun `nothing is written before the key is typed back, and Cancel puts it away`() = kitTest {
        val key = toConfirm()
        for (wrong in listOf("", key.dropLast(1), key.dropLast(1) + if (key.last() == 'A') 'Q' else 'A')) {
            flow.save(wrong).join()
            assertEquals(SetupCopy.KEY_NOT_MATCHING_YET, kit.error, wrong)
        }
        assertFalse(key in kit.toString())
        val made = assertNotNull(flow.kit)
        flow.close()
        assertClosed()
        assertTrue(made.recoveryKey.isWiped)
        assertEquals(emptyList(), gateway.writes)
        assertEquals(RecoveryKeyState.ABSENT, state.recoveryKeyState)
    }

    @Test
    fun `a key made elsewhere is not replaced unasked`() {
        for (fromSettings in listOf(true, false)) kitTest {
            setWrap(theirs)
            flow.open(fromSettings).join()
            assertEquals(RecoveryKitState(Step.FAILED, error = RecoveryKitCopy.EXISTS), kit)
            assertEquals(RecoveryKeyState.PRESENT, state.recoveryKeyState)
            flow.tryAgain().join()
            assertEquals(Step.FAILED, kit.step)
            assertEquals(emptyList(), gateway.writes)
        }
    }

    @Test
    fun `the library never replaces a key`() = kitTest {
        make()
        assertEquals(RecoveryKeyState.PRESENT, state.recoveryKeyState)
        flow.open(fromSettings = false).join()
        assertEquals(RecoveryKitCopy.EXISTS, kit.error)
        assertEquals(1, gateway.writes.size)
    }

    @Test
    fun `an unreadable record is never written over`() {
        for (wrap in listOf(json("version" to 99), json(), JsonPrimitive("damaged"))) kitTest {
            setWrap(wrap)
            session.refreshRecoveryKeyState().join()
            assertEquals(RecoveryKeyState.UNREADABLE, state.recoveryKeyState)
            flow.open(fromSettings = true).join()
            assertEquals(RecoveryKitCopy.UNREADABLE, kit.error)
            assertEquals(emptyList(), gateway.writes)
        }
    }

    @Test
    fun `a change elsewhere while the key is on screen stops the save`() = kitTest {
        val key = toConfirm()
        setWrap(theirs)
        flow.save(key).join()
        assertEquals(Step.CONFIRM, kit.step)
        assertEquals(RecoveryKitCopy.CHANGED, kit.error)
        assertEquals(emptyList(), gateway.writes)
    }

    @Test
    fun `offline makes no key, and trying again later does`() = kitTest {
        gateway.beforeRead = { throw offline }
        flow.open(fromSettings = true).join()
        assertEquals(RecoveryKitState(Step.FAILED, error = RecoveryKitCopy.OFFLINE, canTryAgain = true), kit)
        session.refreshRecoveryKeyState().join()
        assertEquals(RecoveryKeyState.ABSENT, state.recoveryKeyState, "an answer that never came changes nothing")
        gateway.beforeRead = {}
        flow.tryAgain().join()
        assertEquals(Step.SHOW, kit.step)
    }

    @Test
    fun `a build too old to write makes no key`() = kitTest {
        gateway.minAndroidVersion = ClientVersionRead.MinVersion(9999)
        flow.open(fromSettings = true).join()
        assertEquals(RecoveryKitCopy.CLIENT_OUTDATED, kit.error)
        assertEquals(emptyList(), gateway.writes)
    }

    @Test
    fun `leaving at any point of a save clears the key and shows nothing`() {
        for ((name, landing, leave) in waysOut) for (writes in listOf(0, 1)) kitTest {
            val key = toConfirm()
            val made = assertNotNull(flow.kit)
            val gate = Gate()
            if (writes == 0) gateway.beforeWrite = gate::pass else gateway.beforeRead = { if (gateway.writes.isNotEmpty()) gate.pass() }
            val save = flow.save(key)
            gate.untilArrived()
            // Cancel does nothing while it saves: that key may be the one that works.
            flow.close()
            assertEquals(Step.SAVING, kit.step)
            leave()
            val label = "$name, $writes"
            assertClosed(label)
            gate.open()
            save.join()
            assertClosed(label)
            assertEquals(writes, gateway.writes.size, label)
            assertEquals(landing, screen, label)
            assertTrue(made.recoveryKey.isWiped, label)
        }
    }

    @Test
    fun `a lock while it is made shows no key`() = kitTest {
        val gate = Gate()
        gateway.afterRead = { gate.pass() }
        val open = flow.open(fromSettings = true)
        gate.untilArrived()
        assertEquals(Step.PREPARING, kit.step)
        session.lock()
        gate.open()
        open.join()
        assertClosed()
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `an older read does not bring the reminder back`() = kitTest {
        val key = toConfirm()
        val gate = Gate()
        var isHeld = false
        gateway.afterRead = {
            if (!isHeld) {
                isHeld = true
                gate.pass()
            }
        }
        val refresh = session.refreshRecoveryKeyState()
        gate.untilArrived()
        flow.save(key).join()
        assertEquals(RecoveryKeyState.PRESENT, state.recoveryKeyState)
        gate.open()
        refresh.join()
        assertEquals(RecoveryKeyState.PRESENT, state.recoveryKeyState)
    }

    @Test
    fun `a session the server refuses goes to sign-in`() = kitTest {
        gateway.beforeRead = { throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED) }
        flow.open(fromSettings = true).join()
        assertEquals(Screen.SIGN_IN, screen)
        assertClosed()
    }

    // The whole way

    @Test
    fun `it is saved in one write and opens the notes`() = kitTest {
        val key = make()
        assertTrue(kit.savedKey)
        assertEquals(RecoveryKeyState.PRESENT, state.recoveryKeyState)
        assertTrue(state.hasRecoveryKey)
        assertEquals(setOf("vault"), gateway.writes.single().keys)
        flow.clearSaved()
        assertClosed()
        assertTrue(opensWith(key))
    }

    @Test
    fun `a new one replaces the old one once it is saved`() = kitTest {
        val first = make()
        val second = toConfirm()
        assertTrue(kit.replacesKey)
        assertNotEquals(first, second)
        flow.save(second).join()
        assertEquals(2, gateway.writes.size)
        assertFalse(opensWith(first))
        assertTrue(opensWith(second))
    }

    @Test
    fun `a lost answer is retried with the same key and no second write`() = kitTest {
        val key = toConfirm()
        store.scriptWrites(WriteBehaviour.APPLY_THEN_FAIL)
        flow.save(key).join()
        assertEquals(RecoveryKitCopy.MAY_NOT_HAVE_SAVED, kit.error)
        gateway.beforeRead = { throw offline }
        flow.save(key).join()
        assertEquals(RecoveryKitCopy.MAY_NOT_HAVE_SAVED, kit.error, "never that nothing has changed")
        gateway.beforeRead = {}
        assertEquals(key, kit.recoveryKey)
        flow.save(key).join()
        assertNull(kit.step)
        assertEquals(1, gateway.writes.size)
        assertTrue(opensWith(key))
    }

    @Test
    fun `it waits for the migration this unlock started, and the state follows it`() {
        val account = webAccount("unmigrated")
        sessionTest(account) {
            signedIn(account)
            assertEquals(RecoveryKeyState.NOT_READY, state.recoveryKeyState)
            val gate = Gate()
            beforeDerivation = gate::pass
            session.unlock(account.passphrase.toCharArray()).join()
            gate.untilArrived()
            val refresh = session.refreshRecoveryKeyState()
            val open = flow.open(fromSettings = true)
            gate.open()
            refresh.join()
            open.join()
            assertEquals(Step.SHOW, kit.step, kit.error)
            assertEquals(RecoveryKeyState.ABSENT, state.recoveryKeyState)
        }
    }

    // The reminder

    @Test
    fun `the reminder needs five notes, surely no key, a current app and no Not now`() {
        fun due(state: RecoveryKeyState = RecoveryKeyState.ABSENT, notes: Int = 5, isOutdated: Boolean = false, isDismissed: Boolean = false) =
            RecoveryReminder.isDue(state, notes, isOutdated, isDismissed)
        assertTrue(due())
        assertFalse(due(notes = 4))
        assertFalse(due(isOutdated = true))
        assertFalse(due(isDismissed = true))
        for (state in RecoveryKeyState.entries - RecoveryKeyState.ABSENT) assertFalse(due(state, notes = 50), "$state")
    }

    @Test
    fun `Not now is kept for that account only`() {
        val stored = mutableMapOf<String, String>()
        val storage = object : SettingsStorage {
            override fun read(key: String) = stored[key]
            override fun write(key: String, value: String) { stored[key] = value }
        }
        AppSettings(storage).dismissRecoveryReminder(migrated.userId)
        assertTrue(AppSettings(storage).isRecoveryReminderDismissed(migrated.userId))
        assertFalse(AppSettings(storage).isRecoveryReminderDismissed(otherUser.userId))
    }

    @Test
    fun `settings offer nothing they cannot do`() {
        for (state in RecoveryKeyState.entries) {
            assertNull(RecoveryKitCopy.action(state, isOutdated = true))
            val expected = mapOf(RecoveryKeyState.ABSENT to RecoveryKitCopy.MAKE, RecoveryKeyState.PRESENT to RecoveryKitCopy.MAKE_NEW)[state]
            assertEquals(expected, RecoveryKitCopy.action(state, isOutdated = false))
        }
    }
}
