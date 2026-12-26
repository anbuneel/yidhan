package com.yidhan.core.session

import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.hex
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.MovedMarker
import com.yidhan.core.vault.RecoveryKit
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.VaultMigration
import com.yidhan.core.vault.passphraseUnlock
import com.yidhan.core.vault.pending
import com.yidhan.core.vault.recover
import com.yidhan.core.vault.unlocked
import com.yidhan.core.vault.vaultDerivation
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.with
import com.yidhan.core.vault.withVaultField
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

private val NEW_PASSPHRASE get() = RecoveryVector.newPassphrase

/**
 * Unlocking without a connection, from the copy of the key records on this phone
 * (`client-contract.md`, "The copy of the key records"). Where it must not open the notes, or stay
 * open, comes first.
 */
class OfflineUnlockTest {
    private fun failure(reason: AuthGatewayException.Reason) = AuthGatewayException(reason)
    private val offline get() = failure(AuthGatewayException.Reason.NETWORK)
    private val rejected get() = failure(AuthGatewayException.Reason.SESSION_REJECTED)
    private val SessionHarness.noticeText get() = (state.unlockNotice as? UnlockNotice.Message)?.text

    private fun SessionHarness.goOffline() {
        gateway.beforeRead = { throw offline }
    }

    private fun SessionHarness.goOnline() {
        gateway.beforeRead = {}
    }

    private suspend fun SessionHarness.enter(passphrase: String) {
        session.unlock(passphrase.toCharArray()).join()
        settled()
    }

    /** The same phone after the app's process has ended. */
    private fun SessionHarness.relaunched(account: AccountVector = migrated, body: suspend SessionHarness.() -> Unit) = runBlocking {
        gateway.remember(account)
        SessionHarness(this, gateway, biometrics, copy).apply {
            session.start().join()
            body()
        }
    }

    /** Unlocked once with a connection, then ended, and started again without one. */
    private fun offlineLaunch(account: AccountVector = migrated, body: suspend SessionHarness.() -> Unit) = sessionTest(account, otherUser) {
        unlocked(account)
        settled()
        goOffline()
        relaunched(account, body)
    }

    /** Unlocked from the copy. */
    private fun offlineUnlock(account: AccountVector = migrated, body: suspend SessionHarness.() -> Unit) = offlineLaunch(account) {
        enter(account.passphrase)
        assertEquals(Screen.UNLOCKED, screen)
        body()
    }

    /** What another device does: the same `K`, wrapped again under a new passphrase. */
    private suspend fun SessionHarness.changePassphraseElsewhere(account: AccountVector = RecoveryVector.account) {
        val store = gateway.store(account.name)
        store.recover(RecoveryVector.recoveryKeyText).pending.setPassphrase(NEW_PASSPHRASE.toCharArray(), store).wipe()
    }

    /** A copy as every version of the app has written it. */
    private fun copyOf(records: JsonObject) = """{"version":1,"userId":"${migrated.userId}","records":$records}"""

    // The passphrase or the key changed on another device

    @Test
    fun `a passphrase changed on another device locks at the first contact, before anything is sent`() =
        offlineUnlock(RecoveryVector.account) {
            changePassphraseElsewhere()
            goOnline()
            gateway.calls.clear()
            gateway.request()
            // It asked before the request went out. A lock stops the runs behind it, and what is queued needs no key.
            assertEquals(listOf("read", "request"), gateway.calls)
            settled()
            assertEquals(Screen.LOCKED, screen)
            assertNull(heldKeys)
            assertEquals(UnlockCopy.CHANGED_ELSEWHERE, noticeText)
            assertNull(copy.stored)

            // The old one opens nothing, with a connection or without.
            enter(RecoveryVector.account.passphrase)
            assertEquals(Screen.LOCKED, screen)
            goOffline()
            enter(RecoveryVector.account.passphrase)
            assertEquals(Screen.LOCKED, screen)
            goOnline()
            enter(NEW_PASSPHRASE)
            assertEquals(Screen.UNLOCKED, screen)
        }

    @Test
    fun `the words on screen are saved while the key still works`() = offlineUnlock(RecoveryVector.account) {
        val keys = assertNotNull(heldKeys)
        var saved = 0
        session.keyHolder.observeBeforeClear {
            assertFalse(keys.isWiped)
            saved++
        }
        changePassphraseElsewhere()
        goOnline()
        gateway.request()
        assertEquals(1, saved)
        assertTrue(keys.isWiped)
    }

    @Test
    fun `each way the records can change locks, and deletes the copy and the stored fingerprint key`() {
        val changes = mapOf<String, (JsonObject) -> JsonObject>(
            "another generation" to { it.withVaultField("keyCheckVersion", JsonPrimitive(2)) },
            "another wrap" to { it.withVaultField("wrappedKey", JsonPrimitive(Base64.encode(ByteArray(80)))) },
            "another key" to { it.withVaultField("keyCheck", JsonPrimitive(Base64.encode(ByteArray(40)))) },
            "a newer vault" to { it.withVaultField("version", JsonPrimitive(2)) },
            "no vault" to { it.with("vault", null) },
            "nothing" to { JsonObject(emptyMap()) },
        )
        for ((name, change) in changes) sessionTest(migrated) {
            unlocked(migrated)
            session.setBiometrics(true).join()
            settled()
            assertFalse(biometrics.isEmpty, name)
            goOffline()
            relaunched {
                enter(migrated.passphrase)
                assertEquals(Screen.UNLOCKED, screen, name)
                gateway.store("migrated").let { it.metadata = change(it.metadata) }
                goOnline()
                gateway.request()
                settled()
                assertEquals(Screen.LOCKED, screen, name)
                assertNull(heldKeys, name)
                assertNull(copy.stored, name)
                assertTrue(biometrics.isEmpty, name)
                assertNull(state.biometricOffer, name)
            }
        }
    }

    @Test
    fun `a session the server refuses at the first contact ends it, and leaves no copy`() = offlineUnlock {
        gateway.beforeRead = { throw rejected }
        assertFailsWith<AuthGatewayException> { gateway.request() }
        settled()
        assertEquals(Screen.SIGN_IN, screen)
        assertNull(heldKeys)
        assertNull(copy.stored)
    }

    @Test
    fun `while the server cannot be asked nothing goes out and the notes stay open`() = offlineUnlock {
        for (error in listOf(offline, failure(AuthGatewayException.Reason.SERVER))) {
            gateway.beforeRead = { throw error }
            gateway.calls.clear()
            assertEquals(error.reason, assertFailsWith<AuthGatewayException> { gateway.request() }.reason)
            assertEquals(listOf("read"), gateway.calls)
            assertEquals(Screen.UNLOCKED, screen)
        }
    }

    @Test
    fun `an unchanged account goes on, and is asked about once`() = offlineUnlock {
        val keys = heldKeys
        goOnline()
        gateway.calls.clear()
        List(5) { scope.async { gateway.request() } }.awaitAll()
        gateway.request()
        settled()
        assertEquals(listOf("read") + List(6) { "request" }, gateway.calls)
        assertEquals(Screen.UNLOCKED to keys, screen to heldKeys)
        assertNotNull(copy.stored)
    }

    @Test
    fun `an answer for an earlier unlock does not vouch for a later one`() = offlineUnlock(RecoveryVector.account) {
        val gate = Gate()
        goOnline()
        gateway.beforeRead = { gate.pass() }
        val first = scope.async { runCatching { gateway.request("first") } }
        gate.untilArrived()
        session.lock()
        goOffline()
        session.unlock(RecoveryVector.account.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        gate.open()
        assertFailsWith<AuthGatewayException> { first.await().getOrThrow() }
        // Still not asked about.
        assertFailsWith<AuthGatewayException> { gateway.request("second") }
        assertFalse("first" in gateway.calls || "second" in gateway.calls)
    }

    @Test
    fun `an account another device has moved to a vault, with the same passphrase, stays open`() {
        val legacy = webAccount("unmigrated")
        sessionTest(legacy) {
            // Its own follow-up would move it.
            gateway.beforeWrite = { throw offline }
            unlocked(legacy)
            settled()
            goOffline()
            relaunched(legacy) {
                enter(legacy.passphrase)
                val store = gateway.store(legacy.name)
                val elsewhere = passphraseUnlock.unlock(legacy.passphrase.toCharArray(), store).unlocked
                VaultMigration(vaultDerivation).migrate(assertNotNull(elsewhere.followUp.migration), store)
                elsewhere.close()
                goOnline()
                gateway.request()
                assertEquals(Screen.UNLOCKED, screen)
            }
        }
    }

    // No copy where the server answers

    @Test
    fun `an answer from the server is never replaced by the copy`() {
        for (reason in listOf(AuthGatewayException.Reason.SERVER, AuthGatewayException.Reason.SESSION_REJECTED)) offlineLaunch {
            val used = mutableListOf<String>()
            copy.before = { used += it }
            gateway.beforeRead = { throw failure(reason) }
            enter(migrated.passphrase)
            assertNotEquals(Screen.UNLOCKED, screen, reason.name)
            assertNull(heldKeys, reason.name)
            assertFalse("load" in used, reason.name)
        }
        // It has a key, and not in the table. The copy is not used and not replaced, and setup never shows.
        offlineLaunch {
            val records = assertNotNull(copy.stored)
            val used = mutableListOf<String>()
            copy.before = { used += it }
            gateway.beforeRead = { throw failure(AuthGatewayException.Reason.KEY_NOT_IN_TABLE) }
            enter(migrated.passphrase)
            assertEquals(Screen.LOCKED to UnlockCopy.KEY_NOT_IN_TABLE, screen to noticeText)
            assertEquals(emptyList(), used)
            assertEquals(records, copy.stored)
        }
        // The account has no vault any more, and says so.
        offlineLaunch {
            goOnline()
            gateway.store("migrated").metadata = JsonObject(emptyMap())
            enter(migrated.passphrase)
            assertEquals(Screen.SET_UP, screen)
            assertNull(copy.stored)
        }
    }

    /** What an app from before the table stored came from `user_metadata`, and the row began as a copy of that. */
    @Test
    fun `a copy from before the table opens, holds when the row is the same, and locks when the web has changed it`() {
        val account = RecoveryVector.account
        val old = """{"version":1,"userId":"${account.userId}","records":${account.metadata.withVaultField("recoveryWrap", null)}}"""
        for (isChanged in listOf(false, true)) sessionTest(account) {
            gateway.remember(account)
            goOffline()
            copy.stored = old
            session.start().join()
            enter(account.passphrase)
            assertEquals(Screen.UNLOCKED, screen)
            if (isChanged) changePassphraseElsewhere()
            goOnline()
            gateway.request()
            settled()
            assertEquals(if (isChanged) Screen.LOCKED else Screen.UNLOCKED, screen)
            assertEquals(isChanged, copy.stored == null)
        }
    }

    @Test
    fun `a new recovery key made on another device changes nothing here`() = offlineUnlock(RecoveryVector.account) {
        val account = RecoveryVector.account
        val store = gateway.store(account.name)
        RecoveryKit.prepare(account.master(), account.userId, store, replaceExisting = true).commit(store)
        goOnline()
        gateway.request()
        settled()
        assertEquals(Screen.UNLOCKED, screen)
        assertNotNull(copy.stored)
    }

    @Test
    fun `a read that began while a write was on its way does not bring the old records back`() = sessionTest(RecoveryVector.account) {
        val account = RecoveryVector.account
        signedIn(account)
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        settled()
        val gate = Gate()
        // The app has asked whether it may send, and the server has not answered yet.
        gateway.afterMayWrite = { gate.pass() }
        gateway.store(account.name).scriptWrites(WriteBehaviour.APPLY_THEN_FAIL)
        val save = session.saveNewPassphrase(NEW_PASSPHRASE.toCharArray(), NEW_PASSPHRASE.toCharArray())
        gate.untilArrived()
        // The reader locks and unlocks meanwhile. The server still has the old records.
        session.lock()
        session.unlock(account.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        gate.open()
        save.join()
        settled()
        assertNull(copy.stored)
        goOffline()
        session.lock()
        enter(account.passphrase)
        assertEquals(Screen.LOCKED to UnlockCopy.NETWORK, screen to noticeText)
    }

    @Test
    fun `with a connection the passphrase changed elsewhere is the one that opens`() = sessionTest(RecoveryVector.account) {
        unlocked(RecoveryVector.account)
        changePassphraseElsewhere()
        relaunched(RecoveryVector.account) {
            settled()
            enter(RecoveryVector.account.passphrase)
            assertEquals(Screen.LOCKED, screen)
            // The launch has read the new records, so from here on the old one is refused offline too.
            goOffline()
            enter(RecoveryVector.account.passphrase)
            assertEquals(Screen.LOCKED, screen)
            enter(NEW_PASSPHRASE)
            assertEquals(Screen.UNLOCKED, screen)
        }
    }

    @Test
    fun `a read that began before a write does not bring the old records back`() = sessionTest(RecoveryVector.account) {
        val account = RecoveryVector.account
        gateway.remember(account)
        val gate = Gate()
        // The read at launch hangs with the old records, and ends after all else.
        gateway.afterRead = { read -> if (read == 1) gate.pass() }
        val launch = session.start()
        gate.untilArrived()
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        session.saveNewPassphrase(NEW_PASSPHRASE.toCharArray(), NEW_PASSPHRASE.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        gate.open()
        launch.join()
        settled()
        goOffline()
        session.lock()
        enter(account.passphrase)
        assertEquals(Screen.LOCKED, screen)
        enter(NEW_PASSPHRASE)
        assertEquals(Screen.UNLOCKED, screen)
    }

    // No copy, a broken one, another user's

    @Test
    fun `without a copy an offline launch asks for a connection, and never shows setup`() {
        val breaks = mapOf<String, (SessionHarness) -> Unit>(
            "none" to { it.copy.stored = null },
            "the key is lost" to { it.copy.isBroken = true },
            "not ours" to { it.copy.stored = "{" },
            "empty" to { it.copy.stored = "{}" },
            "a later version" to { it.copy.stored = it.copy.stored!!.replace("\"version\":1,\"userId\"", "\"version\":2,\"userId\"") },
            "no salt" to { it.copy.stored = it.copy.stored!!.replace("encryption_salt", "other") },
            "a salt that is not base64" to { it.copy.stored = copyOf(migrated.metadata.with("encryption_salt", JsonPrimitive("*not base64*"))) },
            // An app from before the table could store these: it read them where the marker is.
            "the marker" to { it.copy.stored = copyOf(MovedMarker.fields) },
            "the marker beside a key check" to { it.copy.stored = copyOf(JsonObject(migrated.metadata + MovedMarker.fields)) },
            "the marker beside a vault" to { it.copy.stored = copyOf(migrated.metadata.with("encryption_salt", JsonPrimitive(MovedMarker.SALT))) },
        )
        for ((name, breakIt) in breaks) offlineLaunch {
            breakIt(this)
            assertEquals(Screen.LOCKED, screen, name)
            enter(migrated.passphrase)
            assertEquals(Screen.LOCKED, screen, name)
            assertEquals(UnlockCopy.NETWORK, noticeText, name)
            assertNull(heldKeys, name)
            // Nothing was guessed at, so no try is used up.
            goOnline()
            enter(migrated.passphrase)
            assertEquals(Screen.UNLOCKED, screen, name)
        }
    }

    @Test
    fun `another user's copy is refused`() = sessionTest(migrated, otherUser) {
        unlocked(migrated)
        settled()
        val mine = assertNotNull(copy.stored)
        goOffline()
        relaunched(otherUser) {
            // The sign-in put it away. A copy that comes back all the same opens nothing.
            copy.stored = mine
            enter(migrated.passphrase)
            assertEquals(Screen.LOCKED, screen)
            assertEquals(UnlockCopy.NETWORK, noticeText)
            assertNull(heldKeys)
        }
    }

    @Test
    fun `no copy is left after a sign-out, a deletion or a second account`() {
        sessionTest(migrated, otherUser) {
            unlocked(migrated)
            settled()
            assertNotNull(copy.stored)
            session.signOut().join()
            assertNull(copy.stored)

            session.signIn(otherUser.name, "fake-password").join()
            settled()
            assertTrue(otherUser.userId.value in assertNotNull(copy.stored))
            assertFalse(migrated.userId.value in copy.stored!!)
        }
        sessionTest(migrated) {
            unlocked(migrated)
            session.deletion.begin().join()
            session.deletion.letGo().join()
            session.deletion.confirm(FakeDeletion.PASSWORD).join()
            settled()
            assertEquals(Screen.SIGN_IN, screen)
            assertNull(copy.stored)
        }
        // The sign-in is lost, or the server has ended it.
        for (restore in listOf<suspend () -> SignedInUser?>({ null }, { throw rejected })) offlineLaunch {
            gateway.restore = restore
            SessionHarness(scope, gateway, biometrics, copy).session.start().join()
            settled()
            assertNull(copy.stored)
        }
    }

    @Test
    fun `a sign-out while the copy is being written leaves none, and a read that ends after it writes none`() {
        sessionTest(migrated) {
            val gate = Gate()
            copy.before = { if (it == "save") gate.pass() }
            signedIn(migrated)
            gate.untilArrived()
            val out = session.signOut()
            gate.open()
            out.join()
            settled()
            assertNull(copy.stored)
        }
        sessionTest(migrated) {
            signedIn(migrated)
            val gate = Gate()
            gateway.beforeRead = { gate.pass() }
            val unlock = session.unlock(migrated.passphrase.toCharArray())
            gate.untilArrived()
            session.signOut().join()
            gate.open()
            unlock.join()
            settled()
            assertNull(copy.stored)
        }
    }

    // What an unlock from the copy must not do

    @Test
    fun `it writes nothing, offers nothing and turns nothing on`() {
        for (name in listOf("unmigrated-v1-key-check", "unmigrated", "migrated")) {
            val account = webAccount(name)
            sessionTest(account) {
                gateway.beforeWrite = { throw offline }
                unlocked(account)
                settled()
                goOffline()
                relaunched(account) {
                    gateway.beforeWrite = {}
                    gateway.calls.clear()
                    enter(account.passphrase)
                    assertEquals(Screen.UNLOCKED, screen, name)
                    assertEquals(account.masterKeyHex, heldKeys?.hex(), name)
                    assertEquals(listOf("read"), gateway.calls, name)
                    // The tickets hold keys too.
                    val tickets = returned.single().followUp
                    assertTrue(tickets.migration?.master?.isWiped ?: true, name)
                    assertTrue(tickets.legacyKeyCheckUpgrade?.keys?.isWiped ?: true, name)
                    assertFalse(assertNotNull(state.biometricSetting).isAsking, name)

                    session.setBiometrics(true).join()
                    assertTrue(biometrics.isEmpty, name)
                    assertEquals(BiometricCopy.OFFLINE, state.biometricSetting?.note, name)
                    assertFalse("write" in gateway.calls, name)
                }
            }
        }
    }

    @Test
    fun `turning the fingerprint on asks about the unlock first`() = offlineUnlock(RecoveryVector.account) {
        changePassphraseElsewhere()
        goOnline()
        session.setBiometrics(true).join()
        settled()
        assertEquals(Screen.LOCKED, screen)
        assertTrue(biometrics.isEmpty)
        assertEquals(0, biometrics.prompts)
    }

    @Test
    fun `a recovery key opens nothing from the copy`() = offlineLaunch(RecoveryVector.account) {
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        assertEquals(Screen.LOCKED, screen)
        assertEquals(RecoveryCopy.UNLOCK_FAILED, noticeText)
        assertNull(session.recovery)
    }

    @Test
    fun `a new passphrase that may be on the server leaves no copy of the old one`() = sessionTest(RecoveryVector.account) {
        val account = RecoveryVector.account
        signedIn(account)
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        settled()
        assertNotNull(copy.stored)
        gateway.store(account.name).scriptWrites(WriteBehaviour.APPLY_THEN_FAIL)
        // The write lands, its answer is lost, and the connection with it.
        gateway.beforeWrite = { goOffline() }
        session.saveNewPassphrase(NEW_PASSPHRASE.toCharArray(), NEW_PASSPHRASE.toCharArray()).join()
        settled()
        assertNull(copy.stored)
    }

    @Test
    fun `a new passphrase goes out only once the old copy is gone from the disk, and not after a lock meanwhile`() {
        for (locks in listOf(false, true)) sessionTest(RecoveryVector.account) {
            signedIn(RecoveryVector.account)
            session.useRecoveryKey()
            session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
            settled()
            val deleting = Gate()
            copy.before = { if (it == "delete") deleting.pass() }
            val save = session.saveNewPassphrase(NEW_PASSPHRASE.toCharArray(), NEW_PASSPHRASE.toCharArray())
            deleting.untilArrived()
            // All else that could run has run.
            repeat(100) { yield() }
            assertEquals(emptyList(), gateway.writes)
            if (locks) session.lock()
            deleting.open()
            save.join()
            settled()
            assertEquals(if (locks) 0 else 1, gateway.writes.size)
            assertEquals(if (locks) Screen.LOCKED else Screen.UNLOCKED, screen)
        }
    }

    // The copy itself

    @Test
    fun `it holds the wrapped key, the salts and the key checks, and nothing else`() {
        for (account in listOf(RecoveryVector.account, webAccount("unmigrated"))) sessionTest(account) {
            unlocked(account)
            settled()
            val text = assertNotNull(copy.stored)
            val allowed = setOf(
                "version", "userId", "records", "encryption_salt", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version",
                "vault", "wrapVersion", "kekSalt", "wrappedKey", "wrapIv", "keyCheck", "keyCheckIv", "keyCheckVersion", "migratedAt",
            )
            val fields = Regex("\"([A-Za-z_]+)\":").findAll(text).map { it.groupValues[1] }.toSet()
            assertEquals(emptySet(), fields - allowed)
            val recoveryWrap = (account.metadata["vault"] as? JsonObject)?.get("recoveryWrap") as? JsonObject
            val secrets = listOfNotNull(
                account.passphrase, RecoveryVector.recoveryKeyText, account.masterKeyHex, Base64.encode(heldKeys!!.withBytes { it.copyOf() }),
                (recoveryWrap?.get("wrappedKey") as? JsonPrimitive)?.content,
            )
            for (secret in secrets) assertFalse(secret in text)
        }
    }

    // Where it does open them

    @Test
    fun `a wrong passphrase counts towards the lockout, and says what a change elsewhere needs`() = offlineLaunch {
        repeat(UnlockCopy.MAX_FAILED_ATTEMPTS - 1) {
            enter("not the passphrase 1")
            assertEquals(UnlockCopy.wrongPassphrase(UnlockCopy.MAX_FAILED_ATTEMPTS - 1 - it, isOffline = true), noticeText)
        }
        enter("not the passphrase 1")
        assertEquals(UnlockNotice.LockedOut, state.unlockNotice)
        enter(migrated.passphrase)
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `a sign-in is enough for a copy`() = sessionTest(migrated) {
        signedIn(migrated)
        settled()
        goOffline()
        relaunched {
            enter(migrated.passphrase)
            assertEquals(Screen.UNLOCKED, screen)
        }
    }

    @Test
    fun `a fingerprint opens the notes offline, and is asked about the same way`() = sessionTest(RecoveryVector.account) {
        val account = RecoveryVector.account
        unlocked(account)
        session.setBiometrics(true).join()
        settled()
        goOffline()
        relaunched(account) {
            session.unlockWithBiometrics().join()
            assertEquals(Screen.UNLOCKED, screen)
            assertEquals(account.masterKeyHex, heldKeys?.hex())
            changePassphraseElsewhere()
            goOnline()
            gateway.request()
            settled()
            assertEquals(Screen.LOCKED, screen)
            assertTrue(biometrics.isEmpty)
        }
    }

    @Test
    fun `a fingerprint without a copy opens nothing, and keeps its key`() = sessionTest(migrated) {
        unlocked(migrated)
        session.setBiometrics(true).join()
        settled()
        goOffline()
        relaunched {
            copy.stored = null
            session.unlockWithBiometrics().join()
            assertEquals(Screen.LOCKED, screen)
            assertEquals(UnlockCopy.NETWORK, noticeText)
            assertFalse(biometrics.isEmpty)
        }
    }

    @Test
    fun `it is asked about when the phone is online again, or back in front, with nothing to send`() {
        for (back in listOf<SessionHarness.() -> Unit>({ session.connectionReturned() }, { session.didBecomeActive() })) {
            offlineUnlock(RecoveryVector.account) {
                changePassphraseElsewhere()
                // Still offline: nothing changes, and nothing is said.
                back()
                settled()
                assertEquals(Screen.UNLOCKED to null, screen to state.unlockNotice)
                goOnline()
                back()
                settled()
                assertEquals(Screen.LOCKED, screen)
            }
        }
    }

    @Test
    fun `an unlock with a connection is not asked about`() = sessionTest(migrated) {
        unlocked(migrated)
        settled()
        gateway.calls.clear()
        session.connectionReturned()
        session.didBecomeActive()
        gateway.request()
        settled()
        assertEquals(listOf("request"), gateway.calls)
    }
}
