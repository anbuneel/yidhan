package com.yidhan.core.session

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.hex
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.PassphrasePolicy
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.with
import com.yidhan.core.vault.withVaultField
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.webAccounts
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.JsonObject

private val offline get() = AuthGatewayException(AuthGatewayException.Reason.NETWORK)
private val rejected get() = AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED)

/** Unlocking with a recovery key, over the web's `recovery-reset` account. */
class RecoverySessionTest {
    private val account = RecoveryVector.account
    private val newPassphrase = RecoveryVector.newPassphrase

    private fun recoveryTest(body: suspend SessionHarness.() -> Unit) = sessionTest(account) {
        signedIn(account)
        session.useRecoveryKey()
        body()
    }

    private val SessionHarness.noticeText get() = (state.unlockNotice as? UnlockNotice.Message)?.text
    private val SessionHarness.store get() = gateway.store(account.name)
    private suspend fun SessionHarness.enter(recoveryKey: String = RecoveryVector.recoveryKeyText) = session.unlockWithRecoveryKey(recoveryKey).join()
    private fun SessionHarness.saving(passphrase: String = newPassphrase, confirmation: String = passphrase) =
        session.saveNewPassphrase(passphrase.toCharArray(), confirmation.toCharArray())

    private suspend fun SessionHarness.save(passphrase: String = newPassphrase, confirmation: String = passphrase) = saving(passphrase, confirmation).join()

    /** The keys held back. Not the app's: [VaultKeyHolder] must stay empty. */
    private val SessionHarness.pendingKeys: MasterKey get() = assertNotNull(session.recovery).keys.master

    private fun SessionHarness.assertStillHeldBack(message: String? = null) {
        assertEquals(Screen.NEW_PASSPHRASE, screen, message)
        assertNull(session.keyHolder.keys, message)
        assertNull(session.keyHolder.userId, message)
        assertEquals(false, pendingKeys.isWiped, message)
        assertEquals(false, state.isWorking, message)
    }

    // No key before the new passphrase is saved

    @Test
    fun `the keys stay out of the app until the new passphrase is on the server`() = recoveryTest {
        enter()
        assertStillHeldBack("opened")
        assertEquals(account.masterKeyHex, pendingKeys.hex())
        assertEquals(emptyList(), gateway.writes)

        // During the save, the write included.
        gateway.beforeRead = { assertNull(session.keyHolder.keys) }
        val gate = Gate()
        gateway.beforeWrite = gate::pass
        val save = saving()
        gate.untilArrived()
        assertEquals(Screen.NEW_PASSPHRASE, screen)
        assertTrue(state.isWorking)
        assertNull(session.keyHolder.keys)
        gate.open()
        save.join()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(account.masterKeyHex, assertNotNull(heldKeys).hex())
        assertEquals(account.userId, session.keyHolder.userId)
        assertNull(session.recovery)
    }

    @Test
    fun `no failed save hands out a key`() {
        val failures: Map<String, suspend SessionHarness.() -> String> = mapOf(
            "too short" to { save("short 1"); PassphrasePolicy.Violation.TOO_SHORT.message },
            "empty" to { save(""); PassphrasePolicy.Violation.TOO_SHORT.message },
            "one character class" to { save("abcdefghijklmnop"); PassphrasePolicy.Violation.TOO_FEW_CHARACTER_CLASSES.message },
            "mismatch" to { save(newPassphrase, "$newPassphrase "); RecoveryCopy.MISMATCH },
            "offline" to {
                gateway.beforeRead = { throw offline }
                save()
                RecoveryCopy.OFFLINE
            },
            "refused by the server" to {
                store.scriptWrites(WriteBehaviour.FAIL)
                save()
                RecoveryCopy.MAY_NOT_HAVE_SAVED
            },
            "changed on another device" to {
                store.metadata = store.metadata.withVaultField("wrappedKey", JsonPrimitive(Base64.encode(ByteArray(80))))
                save()
                RecoveryCopy.CHANGED_ELSEWHERE
            },
            "another account's answer" to {
                store.userId = someoneElse
                save()
                RecoveryCopy.CHANGED_ELSEWHERE
            },
        )
        for ((name, fail) in failures) recoveryTest {
            enter()
            val text = fail()
            assertStillHeldBack(name)
            assertEquals(text, state.newPassphraseError, name)
            assertEquals(if (name == "refused by the server") 1 else 0, gateway.writes.size, name)
        }
    }

    @Test
    fun `lock, sign-out, auto-lock and Cancel each wipe the keys held back`() {
        val cancel: Triple<String, Screen, SessionHarness.() -> Unit> = Triple("cancel", Screen.LOCKED) { session.cancelRecovery() }
        for ((name, landing, leave) in waysOut + cancel) recoveryTest {
            enter()
            val key = pendingKeys
            leave()
            assertTrue(key.rawForTesting().all { it == 0.toByte() }, name)
            assertNull(session.recovery, name)
            assertEquals(landing, screen, name)
            assertEquals(false, state.usesRecoveryKey, name)
            // A save tapped at the same moment does nothing.
            save()
            assertEquals(landing, screen, name)
            assertNull(heldKeys, name)
            assertEquals(emptyList(), gateway.writes, name)
        }
    }

    @Test
    fun `leaving while the key is checked drops the result`() {
        for ((name, landing, leave) in waysOut) recoveryTest {
            val gate = Gate()
            // The setup check, then the two reads of a recovery unlock.
            gateway.beforeRead = { if (it == 3) gate.pass() }
            val unlock = session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText)
            gate.untilArrived()
            leave()
            gate.open()
            unlock.join()
            assertEquals(landing, screen, name)
            assertNull(session.recovery, name)
            assertNull(heldKeys, name)
        }
    }

    @Test
    fun `leaving during the save sends no write, and after the write hands out no key`() {
        for ((name, landing, leave) in waysOut) {
            recoveryTest {
                enter()
                val gate = Gate()
                gateway.beforeWrite = gate::pass
                val save = saving()
                gate.untilArrived()
                val key = pendingKeys
                leave()
                gate.open()
                save.join()
                assertEquals(landing, screen, name)
                assertEquals(emptyList(), gateway.writes, name)
                assertTrue(key.isWiped && heldKeys == null, name)
            }
            recoveryTest {
                enter()
                val gate = Gate()
                gateway.beforeRead = { if (gateway.writes.isNotEmpty()) gate.pass() }
                val save = saving()
                gate.untilArrived()
                leave()
                gate.open()
                save.join()
                assertEquals(landing, screen, name)
                assertEquals(1, gateway.writes.size, name)
                assertNull(heldKeys, name)
            }
        }
    }

    // The key itself

    @Test
    fun `a wrong key opens nothing, writes nothing and is not a wrong passphrase`() = recoveryTest {
        val reads = gateway.calls.size
        for (text in listOf("ABCD-EFGH", RecoveryVector.recoveryKeyText.dropLast(1), "not a key at all")) {
            enter(text)
            assertEquals(RecoveryCopy.INVALID_KEY, noticeText, text)
        }
        assertEquals(reads, gateway.calls.size, "text that is no recovery key is not worth a read")
        repeat(6) {
            enter(RecoveryVector.replacedKeyText)
            assertEquals(RecoveryCopy.WRONG_KEY, noticeText)
        }
        assertEquals(Screen.LOCKED, screen)
        assertTrue(state.usesRecoveryKey)
        assertNull(session.recovery)
        assertNull(session.lockoutSecondsRemaining())
        assertEquals(emptyList(), gateway.writes)
    }

    @Test
    fun `an account with no recovery key says so, and no connection says to try again`() {
        for (name in listOf("migrated", "unmigrated", "migrated-malformed-recovery-wrap")) sessionTest(webAccount(name)) {
            signedIn(webAccount(name))
            session.useRecoveryKey()
            enter()
            assertEquals(RecoveryCopy.NO_RECOVERY_KEY, noticeText, name)
            assertEquals(Screen.LOCKED, screen, name)
        }
        recoveryTest {
            gateway.beforeRead = { throw offline }
            enter()
            assertEquals(RecoveryCopy.UNLOCK_FAILED, noticeText)
        }
    }

    @Test
    fun `the recovery key is not tried from the passphrase form, when blank or while another try runs`() = sessionTest(account) {
        signedIn(account)
        val calls = gateway.calls.size
        enter()
        session.useRecoveryKey()
        enter("  ")
        assertEquals(calls, gateway.calls.size)

        val gate = Gate()
        gateway.beforeRead = { gate.pass() }
        val first = session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText)
        gate.untilArrived()
        enter()
        // Its result would land on the other form.
        session.usePassphrase()
        assertTrue(state.usesRecoveryKey)
        assertEquals(calls + 1, gateway.calls.size)
        gate.open()
        first.join()
        assertStillHeldBack()
    }

    @Test
    fun `a session the server refuses lands on sign-in from the key and from the save`() {
        recoveryTest {
            gateway.beforeRead = { throw rejected }
            enter()
            assertEquals(SessionState(Screen.SIGN_IN), state)
        }
        recoveryTest {
            enter()
            val key = pendingKeys
            gateway.beforeRead = { throw rejected }
            save()
            assertEquals(SessionState(Screen.SIGN_IN), state)
            assertTrue(key.isWiped)
        }
    }

    // Saving

    @Test
    fun `the new passphrase and the recovery key open the account, and the old passphrase does not`() = recoveryTest {
        enter()
        save()
        assertEquals(1, gateway.writes.size)
        assertEquals(setOf("vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version"), gateway.writes.single().keys)
        session.lock()
        session.unlock(account.passphrase.toCharArray()).join()
        assertEquals(UnlockCopy.wrongPassphrase(4), noticeText)
        session.unlock(newPassphrase.toCharArray()).join()
        assertEquals(account.masterKeyHex, assertNotNull(heldKeys).hex())
        session.lock()
        session.useRecoveryKey()
        enter()
        assertStillHeldBack()
        settled()
        assertEquals(1, gateway.writes.size)
    }

    @Test
    fun `once a write went out, no failure says that nothing changed`() = recoveryTest {
        enter()
        // It lands, and the read-back finds no connection.
        gateway.beforeRead = { if (gateway.writes.isNotEmpty()) throw offline }
        save()
        assertStillHeldBack()
        assertEquals(RecoveryCopy.MAY_NOT_HAVE_SAVED, state.newPassphraseError)
        // The retry sends nothing, and still cannot know.
        save()
        assertEquals(RecoveryCopy.MAY_NOT_HAVE_SAVED, state.newPassphraseError)
        gateway.beforeRead = {}
        save()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(1, gateway.writes.size)
    }

    @Test
    fun `a recovery works during a lockout and ends it`() = sessionTest(account) {
        signedIn(account)
        repeat(5) { wrongPassphrase() }
        session.useRecoveryKey()
        assertNull(state.unlockNotice)
        enter()
        save()
        assertEquals(Screen.UNLOCKED, screen)
        session.lock()
        assertNull(session.lockoutSecondsRemaining())
    }

    @Test
    fun `the typed passphrases are zeroed whatever happens`() = recoveryTest {
        val typed = List(6) { newPassphrase.toCharArray() }
        session.saveNewPassphrase(typed[0], typed[1]).join() // Nothing to save for.
        enter()
        val mismatch = "Fake new passphrase 99".toCharArray()
        session.saveNewPassphrase(typed[2], mismatch).join()
        session.saveNewPassphrase(typed[3], typed[4]).join()
        assertEquals(Screen.UNLOCKED, screen)
        session.saveNewPassphrase(typed[5], CharArray(0)).join()
        for (chars in typed + listOf(mismatch)) assertContentEquals(CharArray(chars.size), chars)
    }

    // The wording of the unlock screen

    @Test
    fun `the unlock screen knows whether there is a recovery key, through a lock and not through a sign-out`() {
        for (vector in webAccounts.filter { it.name in setOf("migrated", "unmigrated", "migrated-with-recovery-wrap", "migrated-unsupported-recovery-wrap") }) {
            sessionTest(vector) {
                signedIn(vector)
                val has = vector.name.endsWith("recovery-wrap")
                assertEquals(has, state.hasRecoveryKey, vector.name)
                session.unlock(vector.passphrase.toCharArray()).join()
                session.lock()
                assertEquals(has, state.hasRecoveryKey, vector.name)
                session.signOut().join()
                assertEquals(SessionState(Screen.SIGN_IN), state)
            }
        }
        sessionTest(account) {
            signedIn(account)
            store.metadata = JsonObject(emptyMap())
            session.useRecoveryKey()
            enter()
            assertEquals(RecoveryCopy.NO_RECOVERY_KEY, noticeText)
            session.usePassphrase()
            assertNull(state.unlockNotice)
            assertEquals(false, state.usesRecoveryKey)
        }
    }
}
