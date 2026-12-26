package com.yidhan.core.session

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.hex
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.SetupState.Step
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.PassphrasePolicy
import com.yidhan.core.vault.PassphraseSuggestion
import com.yidhan.core.vault.with
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.minutes
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

private const val PASSPHRASE = "fake setup passphrase 07"
private val offline get() = AuthGatewayException(AuthGatewayException.Reason.NETWORK)

/** Setting up a new account on the phone. */
class SetupFlowTest {
    private val account: AccountVector = webAccount("no-salt")

    private fun setupTest(body: suspend SessionHarness.() -> Unit) = sessionTest(account) {
        signedIn(account)
        assertEquals(Screen.SET_UP, screen)
        body()
    }

    private val SessionHarness.setup get() = session.setup
    private val SessionHarness.setupState get() = setup.state.value
    private val SessionHarness.store get() = gateway.store(account.name)

    private suspend fun SessionHarness.choose(passphrase: String = PASSPHRASE, confirmation: String = passphrase) =
        setup.usePassphrase(passphrase.toCharArray(), confirmation.toCharArray()).join()

    /** Up to the recovery key typed back. Returns the key. */
    private suspend fun SessionHarness.toConfirm(): String {
        choose()
        val key = assertNotNull(setupState.recoveryKey)
        setup.confirmRecoveryKey()
        assertEquals(Step.CONFIRM_RECOVERY_KEY, setupState.step)
        return key
    }

    private fun SessionHarness.assertNothingHeld(message: String? = null) {
        assertNull(heldKeys, message)
        assertNull(setup.setup, message)
        assertNull(setup.keys, message)
        assertEquals(SetupState(), setupState.copy(error = null), message)
    }

    // Where it should not fire

    @Test
    fun `nothing is written and no key is out before the recovery key is typed back`() = setupTest {
        setup.newSuggestion()
        val key = toConfirm()
        for (wrong in listOf("", "ABCD", key.dropLast(1), key.dropLast(1) + (if (key.last() == 'A') 'Q' else 'A'))) {
            setup.save(wrong).join()
            assertEquals(SetupCopy.KEY_NOT_MATCHING_YET, setupState.error, wrong)
        }
        setup.open()
        assertEquals(Step.CONFIRM_RECOVERY_KEY, setupState.step)
        assertNull(heldKeys)
        assertEquals(emptyList(), gateway.writes)
        assertEquals(account.metadata, store.metadata)
    }

    @Test
    fun `a passphrase the policy refuses or a mismatch goes nowhere`() = setupTest {
        for ((typed, again, text) in listOf(
            Triple("short 1", "short 1", PassphrasePolicy.Violation.TOO_SHORT.message),
            Triple("", "", PassphrasePolicy.Violation.TOO_SHORT.message),
            Triple("abcdefghijklmnop", "abcdefghijklmnop", PassphrasePolicy.Violation.TOO_FEW_CHARACTER_CLASSES.message),
            Triple(PASSPHRASE, "$PASSPHRASE ", SetupCopy.MISMATCH),
        )) {
            choose(typed, again)
            assertEquals(SetupState(error = text), setupState)
        }
        assertNull(setup.setup)
    }

    @Test
    fun `no other screen offers a suggestion or takes a setup step`() {
        for (name in listOf("migrated", "no-salt-with-vault")) sessionTest(webAccount(name)) {
            suspend fun tryAll(where: String) {
                setup.showSuggestion()
                setup.newSuggestion()
                setup.useSuggestion().join()
                choose()
                setup.confirmRecoveryKey()
                setup.save("ABCD").join()
                setup.open()
                assertEquals(SetupState(), setupState, where)
                assertNull(heldKeys, where)
            }
            tryAll("signed out")
            signedIn(webAccount(name))
            tryAll(name)
            assertEquals(emptyList(), gateway.writes)
        }
    }

    @Test
    fun `an account set up elsewhere meanwhile is never written over, and the reader unlocks`() {
        val other = webAccount("migrated").metadata
        val elsewhere: List<JsonObject> = listOf(
            account.metadata.with("encryption_salt", JsonPrimitive(Base64.encode(ByteArray(32)))),
            account.metadata.with("vault", other.getValue("vault")),
            other,
        )
        for (metadata in elsewhere) setupTest {
            val key = toConfirm()
            store.metadata = metadata
            setup.save(key).join()
            assertEquals(Screen.LOCKED, screen)
            assertEquals(UnlockNotice.Message(SetupCopy.SET_UP_ELSEWHERE), state.unlockNotice)
            assertNothingHeld()
            assertEquals(emptyList(), gateway.writes)
            assertEquals(metadata, store.metadata)
        }
    }

    @Test
    fun `leaving at any point keeps no key, and nothing is sent after it`() {
        // Where the save waits, and how many writes are out by then.
        val points = listOf("before the write" to 0, "during the read-back" to 1)
        for ((name, _, leave) in waysOut) for ((point, writes) in points) setupTest {
            val key = toConfirm()
            val made = assertNotNull(setup.setup)
            val gate = Gate()
            if (writes == 0) gateway.beforeWrite = gate::pass else gateway.beforeRead = { if (gateway.writes.isNotEmpty()) gate.pass() }
            val save = setup.save(key)
            gate.untilArrived()
            assertNull(heldKeys)
            leave()
            gate.open()
            save.join()
            val label = "$name, $point"
            assertTrue(made.built.master.isWiped, label)
            assertNothingHeld(label)
            assertEquals(writes, gateway.writes.size, label)
            // Only once the server is known to hold the setup. The database refuses a setup after the marker.
            settled()
            val isKnown = writes == 1 && name != "sign-out"
            assertEquals(if (isKnown) listOf(account.userId) else emptyList(), gateway.marked, label)
            // The server may hold it once a write went out, so the reader unlocks.
            val landing = if (name == "sign-out") Screen.SIGN_IN else if (writes == 0) Screen.SET_UP else Screen.LOCKED
            assertEquals(landing, screen, label)
        }
    }

    @Test
    fun `leaving while the vault is made leaves step 1 working`() {
        for ((name, _, leave) in waysOut.filter { it.first != "sign-out" }) setupTest {
            val gate = Gate()
            beforeDerivation = gate::pass
            val prepare = setup.usePassphrase(PASSPHRASE.toCharArray(), PASSPHRASE.toCharArray())
            gate.untilArrived()
            assertTrue(setupState.isWorking)
            leave()
            assertEquals(SetupState(), setupState, name)
            gate.open()
            prepare.join()
            assertNothingHeld(name)
            assertEquals(Screen.SET_UP, screen, name)
            choose()
            assertEquals(Step.RECOVERY_KEY, setupState.step, name)
        }
    }

    @Test
    fun `leaving after the save keeps no key, and the passphrase opens the account`() {
        for ((name, landing, leave) in waysOut) setupTest {
            setup.save(toConfirm()).join()
            assertEquals(Step.DONE, setupState.step)
            val waiting = assertNotNull(setup.keys)
            assertNull(heldKeys)
            leave()
            assertTrue(waiting.isWiped, name)
            assertNothingHeld(name)
            setup.open()
            assertEquals(landing, screen, name)
            if (landing == Screen.SIGN_IN) return@setupTest
            assertTrue(state.hasRecoveryKey)
            session.unlock(PASSPHRASE.toCharArray()).join()
            assertEquals(Screen.UNLOCKED, screen, name)
        }
    }

    @Test
    fun `a second tap does nothing while the first works`() = setupTest {
        val gate = Gate()
        beforeDerivation = gate::pass
        setup.newSuggestion()
        val offered = setupState.suggestion
        val first = setup.useSuggestion()
        gate.untilArrived()
        choose()
        setup.newSuggestion()
        assertEquals(offered, setupState.suggestion)
        gate.open()
        first.join()
        val key = assertNotNull(setupState.recoveryKey)
        setup.confirmRecoveryKey()

        val saving = Gate()
        gateway.beforeWrite = saving::pass
        val save = setup.save(key)
        saving.untilArrived()
        setup.save(key).join()
        setup.showRecoveryKeyAgain()
        setup.backToPassphrase()
        assertEquals(Step.CONFIRM_RECOVERY_KEY, setupState.step)
        saving.open()
        save.join()
        assertEquals(1, gateway.writes.size)
        assertEquals(Step.DONE, setupState.step)
    }

    // The suggestion

    @Test
    fun `the suggestion stays until the reader asks for another, leaves step 1 or is away too long`() = setupTest {
        assertNull(setupState.suggestion)
        setup.showSuggestion()
        val first = assertNotNull(setupState.suggestion)
        assertEquals(PassphraseSuggestion.WORD_COUNT, first.split(PassphraseSuggestion.SEPARATOR).size)
        // The phone turned, or a short trip to a password manager.
        setup.showSuggestion()
        session.didEnterBackground()
        time += 5.minutes
        session.didBecomeActive()
        assertEquals(first, setupState.suggestion)
        setup.newSuggestion()
        val second = assertNotNull(setupState.suggestion)
        assertNotEquals(first, second)
        setup.useSuggestion().join()
        assertEquals(Step.RECOVERY_KEY, setupState.step)
        assertNull(setupState.suggestion)
        setup.showSuggestion()
        assertNull(setupState.suggestion, "step 2")
        for ((name, _, leave) in waysOut.sortedBy { it.second == Screen.SIGN_IN }) {
            setup.backToPassphrase()
            setup.showSuggestion()
            assertNotNull(setupState.suggestion, name)
            leave()
            assertNull(setupState.suggestion, name)
        }
    }

    // Failures

    @Test
    fun `a failure before the write says nothing was sent, and one after it does not`() = setupTest {
        val key = toConfirm()
        gateway.beforeRead = { throw offline }
        setup.save(key).join()
        assertEquals(SetupCopy.OFFLINE, setupState.error)
        assertEquals(false, setupState.writeSent)
        gateway.beforeRead = {}
        store.scriptWrites(WriteBehaviour.APPLY_THEN_FAIL)
        setup.save(key).join()
        assertEquals(SetupCopy.NOT_SAVED_YET, setupState.error)
        assertTrue(setupState.writeSent)
        assertNull(setup.keys)

        // The server may hold this setup, so no other one can be started.
        setup.backToPassphrase()
        setup.showRecoveryKeyAgain()
        assertEquals(key, setupState.recoveryKey)
        setup.backToPassphrase()
        setup.confirmRecoveryKey()
        gateway.beforeRead = { throw offline }
        setup.save(key).join()
        assertEquals(SetupCopy.NOT_SAVED_YET, setupState.error, "offline now, but the first write may be there")
        gateway.beforeRead = {}
        setup.save(key).join()
        assertEquals(Step.DONE, setupState.step)
        assertEquals(1, gateway.writes.size)
    }

    @Test
    fun `a session the server refuses goes to sign-in`() = setupTest {
        val key = toConfirm()
        gateway.beforeRead = { throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED) }
        setup.save(key).join()
        assertEquals(SessionState(Screen.SIGN_IN), state)
        assertNothingHeld()
    }

    @Test
    fun `an unlock that finds no salt goes to setup, or says to try again`() = sessionTest(account) {
        gateway.beforeRead = { throw offline }
        signedIn(account)
        assertEquals(Screen.LOCKED, screen)
        // The unlock reads; the second read, for the vault, fails.
        gateway.beforeRead = { if (it == 3) throw offline }
        session.unlock(PASSPHRASE.toCharArray()).join()
        assertEquals(UnlockNotice.Message(UnlockCopy.GENERIC), state.unlockNotice)
        assertEquals(false, state.isWorking)
        session.unlock(PASSPHRASE.toCharArray()).join()
        assertEquals(Screen.SET_UP, screen)
        assertNull(state.unlockNotice)
    }

    // The whole way

    @Test
    fun `one write sets the account up, and the passphrase and the recovery key both open it`() = setupTest {
        choose()
        val first = assertNotNull(setupState.recoveryKey)
        setup.backToPassphrase()
        val key = toConfirm()
        assertNotEquals(first, key)
        setup.showRecoveryKeyAgain()
        assertEquals(key, setupState.recoveryKey)
        setup.confirmRecoveryKey()
        // Typed as a person would.
        setup.save(key.lowercase().replace("-", " ")).join()
        assertEquals(SetupState(Step.DONE), setupState)
        setup.open()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(account.userId, session.keyHolder.userId)
        val master = assertNotNull(heldKeys).hex()
        assertEquals(SetupState(), setupState)
        assertNull(setup.keys)

        val write = gateway.writes.single()
        assertEquals(
            setOf("encryption_salt", "encryption_version", "vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version"),
            write.keys,
        )
        assertTrue("recoveryWrap" in write.getValue("vault").jsonObject)

        session.lock()
        session.unlock(PASSPHRASE.toCharArray()).join()
        assertEquals(master, assertNotNull(heldKeys).hex())
        settled()
        assertEquals(1, gateway.writes.size, "the first unlock has nothing to migrate")
        session.lock()
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(key).join()
        assertEquals(master, assertNotNull(session.recovery).keys.master.hex())
    }

    @Test
    fun `no secret is in the state's text, and typed passphrases are zeroed whatever happens`() = setupTest {
        val typed = List(4) { PASSPHRASE.toCharArray() }
        val mismatch = "fake other passphrase 08".toCharArray()
        setup.usePassphrase(typed[0], mismatch).join()
        setup.usePassphrase(typed[1], typed[2]).join()
        assertEquals("SetupState(RECOVERY_KEY)", setupState.toString())
        setup.usePassphrase(typed[3], CharArray(0)).join()
        for (chars in typed + listOf(mismatch)) assertContentEquals(CharArray(chars.size), chars)
        assertTrue("FAKE-KEY" in SetupCopy.kit("FAKE-KEY"))
        assertTrue(RecoveryCopy.FIELD_LABEL.lowercase() in SetupCopy.kit("").lowercase())
    }
}
