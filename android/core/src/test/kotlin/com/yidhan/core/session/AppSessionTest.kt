package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.hex
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.webAccounts
import com.yidhan.core.vault.with
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.Job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield

private val rejected get() = AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED)
private val offline get() = AuthGatewayException(AuthGatewayException.Reason.NETWORK)

class AppSessionTest {
    /** Nothing held, and [key]'s own bytes are zero. */
    private fun SessionHarness.assertWiped(key: MasterKey?) {
        assertNull(session.keyHolder.keys)
        assertNull(session.keyHolder.userId)
        assertTrue(assertNotNull(key).rawForTesting().all { it == 0.toByte() }, "the key's bytes are not zeroed")
    }

    private val SessionHarness.noticeText get() = (state.unlockNotice as? UnlockNotice.Message)?.text

    // A wrong passphrase unlocks nothing

    @Test
    fun `a wrong passphrase unlocks nothing and five in a row lock the form for a minute`() = sessionTest {
        signedIn(migrated)
        for (left in 4 downTo 1) {
            wrongPassphrase()
            assertEquals(UnlockCopy.wrongPassphrase(left), noticeText)
            assertEquals(Screen.LOCKED, screen)
        }
        wrongPassphrase()
        assertEquals(UnlockNotice.LockedOut, state.unlockNotice)
        assertEquals(60, session.lockoutSecondsRemaining())

        // The right one is not tried during the lockout.
        val reads = gateway.calls.size
        time += 59.seconds
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(Screen.LOCKED, screen)
        assertEquals(1, session.lockoutSecondsRemaining())
        assertEquals(reads, gateway.calls.size)
        assertNull(heldKeys)
        assertTrue(returned.isEmpty())

        time += 1.seconds
        assertNull(session.lockoutSecondsRemaining())
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `a lockout outlasts a sign-out and belongs to its user`() = sessionTest(migrated, otherUser) {
        signedIn(migrated)
        repeat(5) { wrongPassphrase() }
        session.signOut().join()
        session.signIn(otherUser.name, "fake").join()
        assertNull(session.lockoutSecondsRemaining())
        session.signOut().join()
        session.signIn(migrated.name, "fake").join()
        assertEquals(60, session.lockoutSecondsRemaining())
    }

    @Test
    fun `an empty passphrase is not tried`() = sessionTest {
        signedIn(migrated)
        val calls = gateway.calls.size
        session.unlock(CharArray(0)).join()
        assertEquals(UnlockCopy.EMPTY_PASSPHRASE, noticeText)
        assertEquals(calls, gateway.calls.size)
    }

    @Test
    fun `an account read for another user never unlocks`() = sessionTest {
        signedIn(migrated)
        gateway.store("migrated").userId = someoneElse
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(Screen.LOCKED, screen)
        assertEquals(UnlockCopy.GENERIC, noticeText)
        assertNull(heldKeys)
    }

    @Test
    fun `broken metadata, no connection and a missing salt each say so, and none counts as a wrong passphrase`() {
        for ((name, text) in listOf(
            "unmigrated-missing-key-check" to UnlockCopy.INCOMPLETE_KEY_CHECK,
            "unmigrated-unknown-key-check-version" to UnlockCopy.UNSUPPORTED_KEY_CHECK_FORMAT,
        )) sessionTest(webAccount(name)) {
            signedIn(webAccount(name))
            wrongPassphrase()
            assertEquals(text, noticeText, name)
        }
        sessionTest {
            signedIn(migrated)
            // Without a copy of the key records. With one it opens: `OfflineUnlockTest`.
            copy.isBroken = true
            gateway.beforeRead = { throw offline }
            repeat(6) { session.unlock(migrated.passphrase.toCharArray()).join() }
            assertEquals(UnlockCopy.NETWORK, noticeText)
            assertNull(session.lockoutSecondsRemaining())
            gateway.beforeRead = {}
            val store = gateway.store("migrated")
            store.metadata = store.metadata.with("encryption_salt", null)
            session.unlock(migrated.passphrase.toCharArray()).join()
            // It has a key somewhere, so setup here would make a second one.
            assertEquals(Screen.LOCKED to UnlockCopy.KEY_NOT_IN_TABLE, screen to noticeText)
        }
    }

    // Lock clears keys from memory

    @Test
    fun `lock, sign-out and auto-lock each zero the held key`() {
        for ((name, landing, leave) in waysOut) sessionTest {
            unlocked(migrated)
            val key = heldKeys
            assertEquals(migrated.masterKeyHex, assertNotNull(key, name).hex())
            leave()
            assertWiped(key)
            assertEquals(landing, screen, name)
        }
    }

    @Test
    fun `a lock or sign-out during an unlock leaves its keys with nobody`() {
        val waysOut: Map<Screen, SessionHarness.() -> Unit> =
            mapOf(Screen.LOCKED to { session.lock() }, Screen.SIGN_IN to { session.signOut() })
        for ((landing, leave) in waysOut) sessionTest {
            signedIn(migrated)
            val gate = Gate()
            beforeResult = gate::pass
            val unlock = session.unlock(migrated.passphrase.toCharArray())
            gate.untilArrived()
            assertTrue(state.isWorking)
            leave()
            gate.open()
            unlock.join()
            assertEquals(landing, screen)
            assertEquals(false, state.isWorking)
            assertWiped(returned.single().keys)
        }
    }

    @Test
    fun `auto-lock while an unlock runs drops the unlock`() = sessionTest {
        signedIn(migrated)
        val gate = Gate()
        beforeResult = gate::pass
        val unlock = session.unlock(migrated.passphrase.toCharArray())
        gate.untilArrived()
        session.didEnterBackground()
        time += 1.hours
        session.didBecomeActive()
        gate.open()
        unlock.join()
        assertEquals(Screen.LOCKED, screen)
        assertWiped(returned.single().keys)
    }

    @Test
    fun `the typed passphrase is zeroed whatever happens`() = sessionTest {
        val typed = List(4) { migrated.passphrase.toCharArray() }
        session.unlock(typed[0]).join() // Before sign-in: refused.
        signedIn(migrated)
        val wrong = "not the passphrase 1".toCharArray()
        session.unlock(wrong).join()
        session.unlock(typed[1]).join()
        assertEquals(Screen.UNLOCKED, screen)
        session.unlock(typed[2]).join() // Already open.
        session.lock()
        gateway.beforeRead = { throw offline }
        session.unlock(typed[3]).join()
        for (chars in typed + listOf(wrong)) assertContentEquals(CharArray(chars.size), chars)
    }

    @Test
    fun `locking and unlocking again holds a fresh key`() = sessionTest {
        unlocked(migrated)
        val first = heldKeys
        session.lock()
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(migrated.masterKeyHex, assertNotNull(heldKeys).hex())
        assertTrue(assertNotNull(first).isWiped)
    }

    // Auto-lock

    @Test
    fun `auto-lock counts only time in the background, and an hour of it`() = sessionTest {
        assertEquals(1.hours, AppSession.DEFAULT_AUTO_LOCK)
        unlocked(migrated)
        time += 5.hours // In front the whole time.
        session.didBecomeActive()
        assertEquals(Screen.UNLOCKED, screen)
        session.didEnterBackground()
        time += 59.minutes
        session.didBecomeActive()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(false, assertNotNull(heldKeys).isWiped)
        // A second trip starts from zero.
        session.didEnterBackground()
        time += 59.minutes
        session.didBecomeActive()
        assertEquals(Screen.UNLOCKED, screen)
        // Two background signals in one trip count from the first.
        session.didEnterBackground()
        time += 40.minutes
        session.didEnterBackground()
        time += 20.minutes
        session.didBecomeActive()
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `the alarm locks in the background, and only when the time is up`() = sessionTest {
        unlocked(migrated)
        val key = heldKeys
        // In front: a late alarm from an earlier trip does nothing.
        session.lockWhenDue()
        assertEquals(1.hours, session.didEnterBackground())
        time += 59.minutes
        session.lockWhenDue()
        assertEquals(Screen.UNLOCKED, screen)
        // A second signal in one trip counts from the first.
        assertEquals(1.minutes, session.didEnterBackground())
        time += 1.minutes
        session.lockWhenDue()
        // The app has not come back.
        assertEquals(Screen.LOCKED, screen)
        assertWiped(key)

        // Back, and unlocked again: the new key is not locked by the old trip.
        session.didBecomeActive()
        session.unlock(migrated.passphrase.toCharArray()).join()
        time += 2.hours
        session.lockWhenDue()
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `an alarm is asked for only when a key is held or on its way`() = sessionTest {
        session.start().join()
        assertNull(session.didEnterBackground())
        session.didBecomeActive()
        signedIn(migrated)
        assertNull(session.didEnterBackground())
        session.didBecomeActive()
        val gate = Gate()
        beforeResult = gate::pass
        val unlock = session.unlock(migrated.passphrase.toCharArray())
        gate.untilArrived()
        assertEquals(1.hours, session.didEnterBackground())
        gate.open()
        unlock.join()
        time += 1.hours
        session.lockWhenDue()
        assertWiped(returned.single().keys)
    }

    @Test
    fun `the reader's auto-lock time applies, to the account that is open, and off never locks`() = sessionTest {
        val asked = mutableListOf<LowercaseUuid>()
        var choice: Duration? = null
        autoLockAfter = { asked += it; choice }
        unlocked(migrated)
        suspend fun away(time: Duration) {
            session.didEnterBackground()
            this.time += time
            session.didBecomeActive()
        }
        away(1000.hours)
        assertEquals(Screen.UNLOCKED, screen)
        choice = 15.minutes
        away(14.minutes)
        assertEquals(Screen.UNLOCKED, screen)
        away(15.minutes)
        assertEquals(Screen.LOCKED, screen)
        assertEquals(setOf(migrated.userId), asked.toSet())
    }

    @Test
    fun `the alarm gets the reader's auto-lock time, and off sets none and locks nothing`() = sessionTest {
        autoLockAfter = { null }
        unlocked(migrated)
        assertNull(session.didEnterBackground())
        time += 1000.hours
        session.lockWhenDue()
        assertEquals(Screen.UNLOCKED, screen)
        session.didBecomeActive()
        autoLockAfter = { 15.minutes }
        assertEquals(15.minutes, session.didEnterBackground())
        time += 15.minutes
        session.lockWhenDue()
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `a long time in the background changes no other screen`() = sessionTest {
        session.start().join()
        session.didEnterBackground()
        time += 9.hours
        session.didBecomeActive()
        assertEquals(Screen.SIGN_IN, screen)
        session.signIn(migrated.name, "fake").join()
        wrongPassphrase()
        session.didEnterBackground()
        time += 9.hours
        session.didBecomeActive()
        assertEquals(UnlockCopy.wrongPassphrase(4), noticeText)
    }

    // Unlock

    @Test
    fun `every account the web opens unlocks to the web's key`() {
        val opening = webAccounts.filter { account -> runCatching { account.passphrase }.isSuccess }
        assertEquals(15, opening.size)
        for (account in opening) sessionTest(account) {
            unlocked(account)
            assertEquals(Screen.UNLOCKED, screen, account.name)
            assertEquals(account.masterKeyHex, assertNotNull(heldKeys).hex(), account.name)
            assertEquals(account.userId, session.keyHolder.userId)
        }
    }

    // Sign-in, launch and sign-out

    @Test
    fun `an account with no key is set up here, and never one whose key is not in the table`() {
        for ((name, expected) in listOf("no-salt" to Screen.SET_UP, "no-salt-with-vault" to Screen.LOCKED)) sessionTest(webAccount(name)) {
            signedIn(webAccount(name))
            assertEquals(expected, screen, name)
            assertTrue(gateway.writes.isEmpty())
            session.signOut().join()
            assertEquals(Screen.SIGN_IN, screen)
        }
    }

    @Test
    fun `a stored session opens the unlock screen, online or not, and starts once`() {
        for (isOffline in listOf(false, true)) sessionTest {
            gateway.remember(migrated)
            if (isOffline) gateway.beforeRead = { throw offline }
            session.start().join()
            session.start().join()
            assertEquals(Screen.LOCKED, screen)
            assertNull(state.unlockNotice)
            assertEquals(listOf("restore", "read"), gateway.calls)
        }
    }

    @Test
    fun `a session the server refuses lands on sign-in from launch, the first read and an unlock`() {
        sessionTest {
            gateway.restore = { throw rejected }
            session.start().join()
            assertEquals(Screen.SIGN_IN, screen)
        }
        for (refusedRead in 1..2) sessionTest {
            gateway.remember(migrated)
            gateway.beforeRead = { if (it == refusedRead) throw rejected }
            session.start().join()
            session.unlock(migrated.passphrase.toCharArray()).join()
            assertEquals(SessionState(Screen.SIGN_IN), state)
            assertNull(heldKeys)
        }
    }

    @Test
    fun `a sign-in that cannot be opened now shows sign-in and deletes nothing`() = sessionTest(migrated, otherUser) {
        unlocked(migrated)
        session.setBiometrics(true).join()
        settled()
        val (item, records) = assertNotNull(biometrics.stored) to assertNotNull(copy.stored)
        val launches = List(2) { SessionHarness(scope, gateway, biometrics, copy) }
        gateway.restore = { throw AuthGatewayException(AuthGatewayException.Reason.SIGN_IN_NOT_READABLE) }
        for (launch in launches) {
            launch.session.start().join()
            settled()
            assertEquals(SessionState(Screen.SIGN_IN), launch.state)
            assertEquals(item to records, biometrics.stored to copy.stored)
        }
        // The same reader signs in again: the fingerprint still opens the notes.
        launches[0].session.signIn(migrated.name, "fake-password").join()
        settled()
        assertEquals(item, biometrics.stored)
        assertNotNull(launches[0].state.biometricOffer)
        // Someone else signs in, and cannot be read about yet. Nothing of the first reader stays.
        gateway.beforeRead = { throw offline }
        launches[1].session.signIn(otherUser.name, "fake-password").join()
        settled()
        assertTrue(biometrics.isEmpty)
        assertNull(copy.stored)
    }

    @Test
    fun `the marker for older apps follows each passphrase unlock online, and nothing else`() = sessionTest {
        signedIn(migrated)
        wrongPassphrase()
        settled()
        assertEquals(emptyList(), gateway.marked)
        session.unlock(migrated.passphrase.toCharArray()).join()
        session.setBiometrics(true).join()
        settled()
        assertEquals(listOf(migrated.userId), gateway.marked)
        session.lock()
        session.unlockWithBiometrics().join()
        assertEquals(Screen.UNLOCKED, screen)
        session.lock()
        gateway.beforeRead = { throw offline }
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        settled()
        assertEquals(1, gateway.marked.size)
    }

    /** The question can get as far as its first request before it first waits. */
    @Test
    fun `a sign-out stops the marker for older apps from its first step on, and a lock does not`() {
        for (signsOut in listOf(true, false)) sessionTest {
            signedIn(migrated)
            var ending: Job? = null
            gateway.beforeRequests = {
                if (screen == Screen.UNLOCKED) {
                    if (signsOut) ending = session.signOut() else session.lock()
                    yield()
                }
            }
            session.unlock(migrated.passphrase.toCharArray()).join()
            settled()
            ending?.join()
            assertEquals(if (signsOut) Screen.SIGN_IN else Screen.LOCKED, screen)
            assertEquals(if (signsOut) emptyList() else listOf(migrated.userId), gateway.marked)
        }
    }

    @Test
    fun `a late setup check does not touch an unlocked session`() = sessionTest {
        val gate = Gate()
        gateway.remember(migrated)
        gateway.beforeRead = {
            if (it == 1) {
                gate.pass()
                throw rejected
            }
        }
        val start = session.start()
        gate.untilArrived()
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        gate.open()
        start.join()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(false, assertNotNull(heldKeys).isWiped)
    }

    @Test
    fun `a sign-in waits for the sign-out before it`() = sessionTest(migrated, otherUser) {
        signedIn(migrated)
        val gate = Gate()
        gateway.beforeSignOut = gate::pass
        session.signOut()
        assertEquals(Screen.SIGN_IN, screen)
        val signIn = session.signIn(otherUser.name, "fake")
        gate.untilArrived()
        assertTrue(state.isWorking)
        gate.open()
        signIn.join()
        assertEquals(SignedInUser(otherUser.userId), state.user)
        assertEquals(listOf("signOut", "signedOut", "signIn ${otherUser.name}", "read"), gateway.calls.takeLast(4))
    }

    @Test
    fun `a second sign-in or unlock while one runs is ignored, and so is one from the wrong screen`() = sessionTest {
        session.signIn(migrated.name, "fake").join() // Before the launch check.
        session.start().join()
        session.unlock(migrated.passphrase.toCharArray()).join()
        session.lock()
        session.signOut().join()
        assertEquals(listOf("restore"), gateway.calls)
        assertEquals(SessionState(Screen.SIGN_IN), state)
        for ((email, password) in listOf("" to "fake", "  " to "fake", migrated.name to "")) session.signIn(email, password).join()
        assertEquals(listOf("restore"), gateway.calls)

        val signIns = List(2) { session.signIn(" ${migrated.name} ", "fake") }
        signIns.forEach { it.join() }
        assertEquals(listOf("restore", "signIn migrated", "read"), gateway.calls)
        val unlocks = List(2) { session.unlock(migrated.passphrase.toCharArray()) }
        unlocks.forEach { it.join() }
        assertEquals(1, returned.size)
        session.signIn(migrated.name, "fake").join()
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `sign-in errors use the web's words and never the server's`() = sessionTest {
        session.start().join()
        fun server(message: String) = AuthGatewayException(AuthGatewayException.Reason.SERVER, message)
        for ((error, text) in listOf(
            server("Invalid login credentials") to SignInErrorText.INVALID_CREDENTIALS,
            server("Email not confirmed") to SignInErrorText.EMAIL_NOT_CONFIRMED,
            server("Request rate limit reached") to SignInErrorText.RATE_LIMITED,
            server("relation auth.users does not exist") to SignInErrorText.GENERIC,
            offline to SignInErrorText.NETWORK,
            IllegalStateException("secret detail") to SignInErrorText.GENERIC,
        )) {
            gateway.signInError = error
            session.signIn(migrated.name, "fake").join()
            assertEquals(SessionState(Screen.SIGN_IN, signInError = text), state)
        }
        gateway.signInError = null
        session.signIn(migrated.name, "fake").join()
        assertNull(state.signInError)
    }

    @Test
    fun `with no configuration nothing runs`() = runBlocking {
        val session = AppSession(null, this, { _, _ -> error("no unlock") }, { 0.seconds }, { error("no derivation") })
        session.start().join()
        session.signIn("a@example.test", "fake").join()
        session.unlock("fake passphrase".toCharArray()).join()
        session.useRecoveryKey()
        session.unlockWithRecoveryKey("fake key").join()
        session.saveNewPassphrase("fake".toCharArray(), "fake".toCharArray()).join()
        session.cancelRecovery()
        session.lock()
        session.signOut().join()
        session.didEnterBackground()
        session.didBecomeActive()
        assertEquals(SessionState(Screen.NOT_CONFIGURED), session.state.value)
    }
}
