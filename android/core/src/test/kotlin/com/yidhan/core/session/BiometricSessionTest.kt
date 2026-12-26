package com.yidhan.core.session

import com.yidhan.core.biometric.BiometricAvailability
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricItemInfo
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.biometric.BiometricStop
import com.yidhan.core.crypto.KeyCheck
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.withVaultField
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonPrimitive

private val offline get() = AuthGatewayException(AuthGatewayException.Reason.NETWORK)
private val rejected get() = AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED)

/** Unlocking with a fingerprint, over the web's accounts and a phone in memory. */
class BiometricSessionTest {
    private val finger = BiometricKind.FINGERPRINT
    private val SessionHarness.noticeText get() = (state.unlockNotice as? UnlockNotice.Message)?.text
    private val SessionHarness.setting get() = assertNotNull(state.biometricSetting)

    private suspend fun SessionHarness.touch() = session.unlockWithBiometrics().join()

    /** What the unlock screen does whenever it is in front. */
    private suspend fun SessionHarness.inFront() {
        session.startBiometricsIfDue()
        settled()
    }

    private suspend fun SessionHarness.turnOn() = session.setBiometrics(true).join()

    private fun SessionHarness.away(length: Duration) {
        session.didEnterBackground()
        time += length
        session.didBecomeActive()
    }

    /** Unlocked with the passphrase, with the fingerprint turned on. */
    private fun turnedOn(account: AccountVector = migrated, body: suspend SessionHarness.() -> Unit) = sessionTest(account, otherUser) {
        unlocked(account)
        turnOn()
        assertTrue(setting.isOn)
        body()
    }

    /** The same phone after the app's process has ended. */
    private fun SessionHarness.relaunched(body: suspend SessionHarness.() -> Unit) = runBlocking {
        SessionHarness(this, gateway, biometrics).body()
    }

    private fun SessionHarness.assertLockedWithNoKey(message: String? = null) {
        assertEquals(Screen.LOCKED, screen, message)
        assertNull(heldKeys, message)
        assertEquals(false, state.isWorking, message)
        assertTrue(biometrics.opened.all { it.isWiped }, message)
    }

    // Where it must not open the notes

    @Test
    fun `while a recovery waits for its new passphrase, no fingerprint opens the notes`() = turnedOn(RecoveryVector.account) {
        session.lock()
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        assertEquals(Screen.NEW_PASSPHRASE, screen)
        val prompts = biometrics.prompts
        suspend fun assertHeldBack() {
            touch()
            inFront()
            assertEquals(Screen.NEW_PASSPHRASE, screen)
            assertNull(heldKeys)
            assertNull(state.biometricOffer)
            assertEquals(prompts, biometrics.prompts)
        }
        assertHeldBack()
        // Away and back, for less than the auto-lock time.
        away(5.minutes)
        assertHeldBack()
        // A save that failed.
        gateway.store(RecoveryVector.account.name).scriptWrites(WriteBehaviour.FAIL)
        session.saveNewPassphrase(RecoveryVector.newPassphrase.toCharArray(), RecoveryVector.newPassphrase.toCharArray()).join()
        assertHeldBack()
    }

    @Test
    fun `a save of the new passphrase deletes the stored key, whatever becomes of it`() {
        for (behaviour in WriteBehaviour.entries) turnedOn(RecoveryVector.account) {
            session.lock()
            session.useRecoveryKey()
            session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
            gateway.store(RecoveryVector.account.name).scriptWrites(behaviour)
            session.saveNewPassphrase(RecoveryVector.newPassphrase.toCharArray(), RecoveryVector.newPassphrase.toCharArray()).join()
            assertTrue(biometrics.isEmpty, behaviour.name)
            session.lock()
            assertNull(state.biometricOffer, behaviour.name)
        }
    }

    @Test
    fun `a save that never went out keeps the stored key`() = turnedOn(RecoveryVector.account) {
        session.lock()
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        gateway.beforeRead = { throw offline }
        session.saveNewPassphrase(RecoveryVector.newPassphrase.toCharArray(), RecoveryVector.newPassphrase.toCharArray()).join()
        assertEquals(RecoveryCopy.OFFLINE, state.newPassphraseError)
        assertNull(heldKeys)
        gateway.beforeRead = {}
        session.cancelRecovery()
        touch()
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `the recovery-key form starts no prompt, and leaving it starts none`() = turnedOn {
        away(1.hours)
        session.useRecoveryKey()
        val prompts = biometrics.prompts
        touch()
        inFront()
        away(5.minutes)
        inFront()
        session.usePassphrase()
        inFront()
        assertEquals(prompts, biometrics.prompts)
        assertLockedWithNoKey()
        // The button is back.
        touch()
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `a passphrase changed on another device is caught, and the key is deleted`() = turnedOn {
        session.lock()
        val store = gateway.store("migrated")
        store.metadata = store.metadata.withVaultField("keyCheckVersion", JsonPrimitive(assertNotNull(biometrics.item).info.keyCheckVersion + 1))
        touch()
        assertLockedWithNoKey()
        assertEquals(1, biometrics.opened.size)
        assertEquals(BiometricCopy.outOfDate(finger), noticeText)
        assertNull(state.biometricOffer)
        assertTrue(biometrics.isEmpty)
        // The passphrase works, and turning it on again is offered.
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertTrue(setting.isAsking)
    }

    @Test
    fun `a key that fails the key check opens nothing and is deleted`() = turnedOn {
        session.lock()
        biometrics.plant(masterKey("cd".repeat(64)), assertNotNull(biometrics.item).info)
        touch()
        assertLockedWithNoKey()
        assertTrue(biometrics.isEmpty)
        assertEquals(BiometricCopy.outOfDate(finger), noticeText)
    }

    @Test
    fun `a new fingerprint forces the passphrase, with no prompt`() = turnedOn {
        session.lock()
        biometrics.enrolAnother()
        val prompts = biometrics.prompts
        touch()
        assertLockedWithNoKey()
        assertEquals(prompts, biometrics.prompts)
        assertEquals(BiometricCopy.changed(finger), noticeText)
        assertNull(state.biometricOffer)
        assertTrue(biometrics.isEmpty)
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(false, setting.isOn)
    }

    @Test
    fun `removing every fingerprint deletes the key on the next lock screen`() = turnedOn {
        biometrics.available = BiometricAvailability.NOT_ENROLLED
        session.lock()
        assertNull(state.biometricOffer)
        assertEquals(BiometricCopy.changed(finger), noticeText)
        assertTrue(biometrics.isEmpty)
    }

    @Test
    fun `another account's key is never offered or opened`() = turnedOn {
        session.signOut().join()
        signedIn(otherUser)
        biometrics.plant(migrated.master(), assertNotNull(BiometricItemInfo.of(migrated.master(), migrated.account)))
        session.lock()
        assertNull(state.biometricOffer)
        touch()
        assertLockedWithNoKey()
    }

    @Test
    fun `sign-out and a refused session leave no key`() {
        turnedOn {
            session.signOut().join()
            assertTrue(biometrics.isEmpty)
        }
        turnedOn {
            session.lock()
            gateway.beforeRead = { throw rejected }
            touch()
            assertEquals(Screen.SIGN_IN, screen)
            assertNull(heldKeys)
            assertTrue(biometrics.isEmpty)
            assertTrue(biometrics.opened.single().isWiped)
        }
    }

    @Test
    fun `leaving during the prompt or the read drops the key`() {
        for ((name, landing, leave) in waysOut) for (stage in listOf("prompt", "read")) turnedOn {
            session.lock()
            val gate = Gate()
            if (stage == "prompt") biometrics.duringPrompt = gate::pass else gateway.beforeRead = { gate.pass() }
            val unlock = session.unlockWithBiometrics()
            gate.untilArrived()
            leave()
            gate.open()
            unlock.join()
            assertEquals(landing, screen, "$name during the $stage")
            assertNull(heldKeys, "$name during the $stage")
            assertTrue(biometrics.opened.single().isWiped, "$name during the $stage")
        }
    }

    @Test
    fun `leaving while it is turned on stores nothing`() {
        for ((name, _, leave) in waysOut) for (stage in listOf("prompt", "read")) sessionTest {
            unlocked(migrated)
            val gate = Gate()
            if (stage == "prompt") biometrics.duringPrompt = gate::pass else gateway.beforeRead = { gate.pass() }
            val turningOn = session.setBiometrics(true)
            gate.untilArrived()
            leave()
            gate.open()
            turningOn.join()
            assertTrue(biometrics.isEmpty, "$name during the $stage")
            assertNull(state.biometricSetting, "$name during the $stage")
        }
    }

    @Test
    fun `it is off until the reader turns it on, and nothing is stored or asked for`() = sessionTest {
        unlocked(migrated)
        assertEquals(false, setting.isOn)
        session.lock()
        assertNull(state.biometricOffer)
        touch()
        away(1.hours)
        inFront()
        assertLockedWithNoKey()
        assertEquals(0, biometrics.prompts)
        assertTrue(biometrics.isEmpty)
    }

    @Test
    fun `it cannot be turned on while locked, or for a phone that has none`() {
        sessionTest {
            signedIn(migrated)
            turnOn()
            assertTrue(biometrics.isEmpty)
        }
        for (none in listOf(BiometricAvailability.NOT_ENROLLED, BiometricAvailability.UNAVAILABLE)) sessionTest {
            biometrics.available = none
            unlocked(migrated)
            assertNull(state.biometricSetting)
            turnOn()
            assertEquals(0, biometrics.prompts)
        }
    }

    // When the prompt opens by itself

    @Test
    fun `a cold start opens the prompt once and unlocks`() = turnedOn {
        gateway.remember(migrated)
        relaunched {
            session.start().join()
            assertEquals(Screen.LOCKED, screen)
            val reads = gateway.calls.count { it == "read" }
            inFront()
            assertEquals(Screen.UNLOCKED, screen)
            assertEquals(migrated.masterKeyHex, assertNotNull(heldKeys).hex())
            assertEquals(migrated.userId, session.keyHolder.userId)
            // The key check of a fresh read decided, and nothing was written.
            assertEquals(reads + 1, gateway.calls.count { it == "read" })
            assertEquals(emptyList(), gateway.writes)
            assertEquals(false, setting.isAsking)
        }
    }

    @Test
    fun `the setup check's late answer cannot move the open app`() = turnedOn {
        gateway.remember(migrated)
        relaunched {
            val gate = Gate()
            var reads = 0
            gateway.beforeRead = {
                if (++reads == 1) {
                    gate.pass()
                    throw rejected
                }
            }
            session.start()
            gate.untilArrived()
            touch()
            assertEquals(Screen.UNLOCKED, screen)
            gate.open()
            settled()
            assertEquals(Screen.UNLOCKED, screen)
            assertNotNull(heldKeys)
        }
    }

    @Test
    fun `it opens after an auto-lock, but not after Lock now until the reader comes back`() = turnedOn {
        away(1.hours)
        assertLockedWithNoKey()
        inFront()
        assertEquals(Screen.UNLOCKED, screen)

        session.lock()
        val prompts = biometrics.prompts
        inFront()
        assertLockedWithNoKey()
        assertEquals(prompts, biometrics.prompts)
        away(1.minutes)
        inFront()
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `a prompt that ends without a match does not open again by itself, and the button still works`() {
        val texts = mapOf(
            BiometricStop.CANCELLED to null,
            BiometricStop.LOCKED_OUT to BiometricCopy.LOCKED_OUT,
            BiometricStop.FAILED to BiometricCopy.unavailable(finger),
        )
        for ((stop, text) in texts) turnedOn {
            away(1.hours)
            biometrics.stop = stop
            inFront()
            val prompts = biometrics.prompts
            inFront()
            assertEquals(prompts, biometrics.prompts, stop.name)
            assertLockedWithNoKey(stop.name)
            assertEquals(text, noticeText, stop.name)
            // Not a wrong passphrase: all five tries are left.
            wrongPassphrase()
            assertEquals(UnlockCopy.wrongPassphrase(4), noticeText, stop.name)
            biometrics.stop = null
            touch()
            assertEquals(Screen.UNLOCKED, screen, stop.name)
        }
    }

    @Test
    fun `a prompt that stayed open through the background does not open again when cancelled`() = turnedOn {
        session.lock()
        val gate = Gate()
        biometrics.duringPrompt = gate::pass
        biometrics.stop = BiometricStop.CANCELLED
        val unlock = session.unlockWithBiometrics()
        gate.untilArrived()
        away(1.minutes)
        gate.open()
        unlock.join()
        val prompts = biometrics.prompts
        inFront()
        assertEquals(prompts, biometrics.prompts)
        assertLockedWithNoKey()
        away(1.minutes)
        inFront()
        assertEquals(prompts + 1, biometrics.prompts)
    }

    @Test
    fun `a lockout opens no prompt`() = turnedOn {
        session.lock()
        repeat(5) { wrongPassphrase() }
        away(1.minutes / 2)
        val prompts = biometrics.prompts
        inFront()
        assertEquals(prompts, biometrics.prompts)
        assertLockedWithNoKey()
    }

    @Test
    fun `one prompt at a time, and no passphrase or recovery key while it runs`() = turnedOn {
        session.lock()
        val gate = Gate()
        biometrics.duringPrompt = gate::pass
        val unlock = session.unlockWithBiometrics()
        gate.untilArrived()
        val prompts = biometrics.prompts
        touch()
        session.startBiometricsIfDue()
        session.useRecoveryKey()
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(false, state.usesRecoveryKey)
        assertEquals(prompts, biometrics.prompts)
        assertNull(heldKeys)
        gate.open()
        unlock.join()
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `offline without a copy, or a server error, opens nothing and keeps the key`() {
        val texts = mapOf(offline to UnlockCopy.NETWORK, AuthGatewayException(AuthGatewayException.Reason.SERVER) to UnlockCopy.GENERIC)
        for ((error, text) in texts) turnedOn {
            session.lock()
            copy.isBroken = error.reason == AuthGatewayException.Reason.NETWORK
            gateway.beforeRead = { throw error }
            touch()
            assertLockedWithNoKey(text)
            assertEquals(text, noticeText)
            gateway.beforeRead = {}
            touch()
            assertEquals(Screen.UNLOCKED, screen, text)
        }
    }

    @Test
    fun `a reader that does not work right now is not offered, and the key stays`() = turnedOn {
        biometrics.available = BiometricAvailability.UNAVAILABLE
        session.lock()
        assertNull(state.biometricOffer)
        biometrics.available = BiometricAvailability.AVAILABLE
        session.lock()
        assertNotNull(state.biometricOffer)
    }

    // Turning it on and off

    @Test
    fun `turning it on stores the held key under the vault's version, after the prompt`() = sessionTest {
        unlocked(migrated)
        biometrics.duringPrompt = {
            assertTrue(biometrics.isEmpty)
            assertTrue(setting.isWorking)
        }
        turnOn()
        assertEquals(BiometricSetting(finger, isOn = true), setting)
        assertEquals(BiometricItemInfo.of(migrated.master(), migrated.account), assertNotNull(biometrics.item).info)
        assertEquals(emptyList(), gateway.writes)
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `a failure leaves it off and says why`() {
        val failures: Map<String, SessionHarness.() -> Unit> = mapOf(
            BiometricCopy.NOT_CONFIRMED to { biometrics.stop = BiometricStop.CANCELLED },
            BiometricCopy.STILL_LOCKED_OUT to { biometrics.stop = BiometricStop.LOCKED_OUT },
            BiometricCopy.FAILED to { biometrics.stop = BiometricStop.FAILED },
            BiometricCopy.OFFLINE to { gateway.beforeRead = { throw offline } },
        )
        for ((text, fail) in failures) sessionTest {
            unlocked(migrated)
            fail()
            turnOn()
            assertEquals(BiometricSetting(finger, isOn = false, note = text), setting)
            assertTrue(biometrics.isEmpty, text)
            session.dismissBiometricNote()
            assertNull(setting.note)
        }
    }

    @Test
    fun `a held key the server no longer knows is not stored`() = sessionTest {
        unlocked(migrated)
        val other = KeyCheck.create(masterKey("cd".repeat(64)), migrated.userId)
        gateway.store("migrated").metadata = migrated.metadata
            .withVaultField("keyCheck", JsonPrimitive(other.keyCheck)).withVaultField("keyCheckIv", JsonPrimitive(other.keyCheckIv))
        turnOn()
        assertEquals(BiometricCopy.FAILED, setting.note)
        assertEquals(0, biometrics.prompts)
        assertTrue(biometrics.isEmpty)
    }

    @Test
    fun `turned on during the migration, it waits for the new vault`() {
        val unmigrated = webAccount("unmigrated")
        sessionTest(unmigrated) {
            val gate = Gate()
            gateway.beforeWrite = gate::pass
            unlocked(unmigrated)
            gate.untilArrived()
            val turningOn = session.setBiometrics(true)
            assertEquals(0, biometrics.prompts)
            gate.open()
            turningOn.join()
            assertTrue(setting.isOn)
            session.lock()
            touch()
            assertEquals(unmigrated.masterKeyHex, assertNotNull(heldKeys).hex())
        }
    }

    @Test
    fun `turning it off deletes the key, and the question does not come back`() = turnedOn {
        session.setBiometrics(false).join()
        assertTrue(biometrics.isEmpty)
        assertEquals(BiometricSetting(finger, isOn = false), setting)
        session.lock()
        assertNull(state.biometricOffer)
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(false, setting.isAsking)
    }

    @Test
    fun `a passphrase unlock asks once, and Not now is remembered over a sign-out`() = sessionTest {
        unlocked(migrated)
        assertTrue(setting.isAsking)
        // A lock drops the question unanswered.
        session.lock()
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertTrue(setting.isAsking)
        session.declineBiometrics()
        assertEquals(false, setting.isAsking)
        session.signOut().join()
        unlocked(migrated)
        assertEquals(false, setting.isAsking)
        // Still there to turn on.
        turnOn()
        assertTrue(setting.isOn)
    }

    @Test
    fun `after a sign-out the passphrase is needed once, and the question comes back`() = turnedOn {
        session.signOut().join()
        signedIn(migrated)
        assertNull(state.biometricOffer)
        inFront()
        assertLockedWithNoKey()
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertTrue(setting.isAsking)
    }

    @Test
    fun `an unlock with a fingerprint does not ask`() = turnedOn {
        session.lock()
        touch()
        assertEquals(BiometricSetting(finger, isOn = true), setting)
    }
}
