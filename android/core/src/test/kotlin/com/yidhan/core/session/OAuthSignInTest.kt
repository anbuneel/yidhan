package com.yidhan.core.session

import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonObject

private const val CODE = "11111111-2222-4333-8444-555555555555"
private const val OTHER_CODE = "99999999-2222-4333-8444-555555555555"
private fun callback(code: String = CODE) = "com.yidhan.app://auth-callback?code=$code"

class OAuthSignInTest {
    /** Every address the browser was sent to. */
    private val opened = mutableListOf<String>()

    private fun SessionHarness.tap(provider: OAuthProvider = OAuthProvider.GOOGLE) =
        session.signIn(provider) { opened.add(it) }.also { gateway.codes[CODE] = migrated.name }

    private fun SessionHarness.exchanges() = gateway.calls.filter { it.startsWith("exchange") }

    /** [arrive] sends nothing and changes nothing the reader sees. */
    private suspend fun SessionHarness.assertIgnored(arrive: suspend () -> Unit) {
        val state = state
        val calls = gateway.calls.toList()
        val keys = heldKeys
        arrive()
        assertEquals(state, this.state)
        assertEquals(calls, gateway.calls)
        assertEquals(keys, heldKeys)
    }

    // Callbacks that must be ignored

    @Test
    fun `a callback the app did not ask for is ignored on every screen`() {
        val screens: Map<Screen, suspend SessionHarness.() -> Unit> = mapOf(
            Screen.SIGN_IN to { session.start().join() },
            Screen.LOCKED to { signedIn(migrated) },
            Screen.UNLOCKED to { unlocked(migrated) },
        )
        for ((expected, reach) in screens) sessionTest {
            gateway.codes[CODE] = migrated.name
            reach()
            assertEquals(expected, screen)
            assertIgnored {
                session.handleSignInCallback(callback()).join()
                session.handleSignInCallback("com.yidhan.app://auth-callback?error=access_denied").join()
                session.handleSignInCallback("com.yidhan.app://auth-callback").join()
            }
        }
    }

    @Test
    fun `the same callback a second time is ignored, even while a new sign-in waits`() = sessionTest {
        session.start().join()
        tap().join()
        session.handleSignInCallback(callback()).join()
        assertEquals(Screen.LOCKED, screen)
        assertIgnored { session.handleSignInCallback(callback()).join() }

        session.signOut().join()
        assertIgnored { session.handleSignInCallback(callback()).join() }
        tap().join()
        assertIgnored { session.handleSignInCallback(callback()).join() }
        // The new sign-in still gets its own.
        gateway.codes[OTHER_CODE] = migrated.name
        session.handleSignInCallback(callback(OTHER_CODE)).join()
        assertEquals(Screen.LOCKED, screen)
        assertEquals(listOf("exchange $CODE", "exchange $OTHER_CODE"), exchanges())
    }

    @Test
    fun `the same callback twice at once is exchanged once`() = sessionTest {
        session.start().join()
        tap().join()
        val gate = Gate()
        gateway.beforeExchange = gate::pass
        val first = session.handleSignInCallback(callback())
        gate.untilArrived()
        assertIgnored { session.handleSignInCallback(callback()).join() }
        assertIgnored { session.handleSignInCallback(callback(OTHER_CODE)).join() }
        gate.open()
        first.join()
        assertEquals(Screen.LOCKED, screen)
        assertEquals(listOf("exchange $CODE"), exchanges())
    }

    @Test
    fun `a callback after the reader closed the browser is ignored, and nothing is said`() = sessionTest {
        session.start().join()
        tap().join()
        assertEquals(OAuthProvider.GOOGLE, state.oauthProvider)
        session.returnedToApp()
        assertEquals(SessionState(Screen.SIGN_IN), state)
        assertIgnored { session.handleSignInCallback(callback()).join() }
        // Nor does it count for the next sign-in.
        tap(OAuthProvider.GITHUB).join()
        assertIgnored { session.handleSignInCallback(callback()).join() }
        assertEquals(OAuthProvider.GITHUB, state.oauthProvider)
    }

    @Test
    fun `a callback after an email sign-in is ignored`() = sessionTest(migrated, otherUser) {
        session.start().join()
        tap().join()
        gateway.codes[CODE] = otherUser.name
        session.returnedToApp()
        session.signIn(migrated.name, "fake").join()
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        assertIgnored { session.handleSignInCallback(callback()).join() }
        assertEquals(migrated.userId, session.keyHolder.userId)
    }

    @Test
    fun `an email sign-in ends a browser sign-in left on disk by an earlier process`() = sessionTest {
        session.start().join()
        oauthRequest.save(OAuthRequest.new(OAuthProvider.GOOGLE))
        session.signIn(migrated.name, "fake").join()
        assertNull(oauthRequest.load())
        assertIgnored { session.handleSignInCallback(callback()).join() }
    }

    @Test
    fun `an address that is not the callback does not use up the sign-in`() = sessionTest {
        session.start().join()
        tap().join()
        assertIgnored {
            session.handleSignInCallback("com.yidhan.app://auth-callback/x?code=$CODE").join()
            session.handleSignInCallback("https://yidhan.vercel.app/?code=$CODE").join()
            session.handleSignInCallback("not an address").join()
        }
        session.handleSignInCallback(callback()).join()
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `a callback on the recovery-key screens is ignored, and the held-back keys stay`() = sessionTest(RecoveryVector.account) {
        gateway.codes[CODE] = RecoveryVector.account.name
        signedIn(RecoveryVector.account)
        session.useRecoveryKey()
        assertIgnored { session.handleSignInCallback(callback()).join() }
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        assertEquals(Screen.NEW_PASSPHRASE, screen)
        val recovery = session.recovery
        assertIgnored {
            session.handleSignInCallback(callback(OTHER_CODE)).join()
            session.returnedToApp()
        }
        assertSame(recovery, session.recovery)
        assertEquals(false, recovery?.keys?.master?.isWiped)
        session.cancelRecovery()
    }

    // Starting one

    @Test
    fun `nothing starts off the sign-in screen, while another sign-in runs, or with no project`() = sessionTest {
        tap().join()
        assertEquals(Screen.STARTING, screen)
        session.start().join()
        tap().join()
        assertEquals(1, opened.size)
        tap(OAuthProvider.GITHUB).join()
        session.signIn(migrated.name, "fake").join()
        assertEquals(OAuthProvider.GOOGLE, state.oauthProvider)
        session.handleSignInCallback(callback()).join()
        tap().join()
        session.unlock(migrated.passphrase.toCharArray()).join()
        tap().join()
        assertEquals(1, opened.size)
        assertEquals(Screen.UNLOCKED, screen)

        val none = AppSession(null, scope, { _, _ -> error("not used") }, { time }, { error("not used") })
        none.signIn(OAuthProvider.GOOGLE) { opened.add(it) }.join()
        none.handleSignInCallback(callback()).join()
        none.returnedToApp()
        assertEquals(SessionState(Screen.NOT_CONFIGURED), none.state.value)
        assertEquals(1, opened.size)
    }

    @Test
    fun `an email sign-in that is running blocks a browser one`() = sessionTest {
        session.start().join()
        val gate = Gate()
        gateway.beforeRead = { gate.pass() }
        val email = session.signIn(migrated.name, "fake")
        gate.untilArrived()
        tap().join()
        assertTrue(opened.isEmpty())
        gate.open()
        email.join()
    }

    @Test
    fun `a sign-in waits for the last sign-out, and coming back meanwhile does not end it`() = sessionTest {
        signedIn(migrated)
        val gate = Gate()
        gateway.beforeSignOut = gate::pass
        session.signOut()
        val tap = tap()
        session.returnedToApp()
        assertTrue(opened.isEmpty())
        assertEquals(OAuthProvider.GOOGLE, state.oauthProvider)
        gate.open()
        tap.join()
        assertEquals(1, opened.size)
    }

    @Test
    fun `no browser says so and leaves nothing waiting`() = sessionTest {
        session.start().join()
        session.signIn(OAuthProvider.GOOGLE) { false }.join()
        assertEquals(SessionState(Screen.SIGN_IN, signInError = SignInErrorText.GENERIC), state)
        assertNull(oauthRequest.load())
    }

    // The callback it waits for

    @Test
    fun `a finished sign-in lands on the unlock screen and unlocks nothing`() {
        for (provider in OAuthProvider.entries) sessionTest {
            session.start().join()
            tap(provider).join()
            assertTrue(state.isWorking)
            session.handleSignInCallback(callback()).join()
            // The app coming to the front right after the callback changes nothing.
            session.returnedToApp()
            assertEquals(SessionState(Screen.LOCKED, SignedInUser(migrated.userId), recoveryKeyState = RecoveryKeyState.ABSENT), state)
            assertNull(heldKeys)
            assertNull(oauthRequest.load())
            assertTrue(gateway.writes.isEmpty())
        }
        val fresh = webAccount("migrated")
        sessionTest(fresh) {
            session.start().join()
            tap().join()
            gateway.store(fresh.name).metadata = JsonObject(emptyMap())
            session.handleSignInCallback(callback()).join()
            // A new account goes on to setup, and still opens nothing.
            assertEquals(Screen.SET_UP, screen)
            assertNull(heldKeys)
        }
    }

    @Test
    fun `a recovery key works after a browser sign-in, and holds the keys back`() = sessionTest(RecoveryVector.account) {
        session.start().join()
        tap().join()
        gateway.codes[CODE] = RecoveryVector.account.name
        session.handleSignInCallback(callback()).join()
        session.returnedToApp()
        assertEquals(SessionState(Screen.LOCKED, SignedInUser(RecoveryVector.account.userId), hasRecoveryKey = true, recoveryKeyState = RecoveryKeyState.PRESENT), state)
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
        assertEquals(Screen.NEW_PASSPHRASE, screen)
        assertNull(heldKeys)
        val passphrase = RecoveryVector.newPassphrase
        session.saveNewPassphrase(passphrase.toCharArray(), passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, screen)
        session.lock()
    }

    @Test
    fun `the app coming to the front during the exchange does not end it`() = sessionTest {
        session.start().join()
        tap().join()
        val gate = Gate()
        gateway.beforeExchange = gate::pass
        val job = session.handleSignInCallback(callback())
        gate.untilArrived()
        assertIgnored { session.returnedToApp() }
        gate.open()
        job.join()
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `a callback that starts a new process finishes the sign-in`() = sessionTest {
        // The process that opened the browser is gone. Its request is on disk.
        gateway.codes[CODE] = migrated.name
        oauthRequest.save(OAuthRequest.new(OAuthProvider.GITHUB))
        val gate = Gate()
        gateway.restore = { gate.pass(); null }
        val job = session.handleSignInCallback(callback())
        gate.untilArrived()
        // The new main screen comes up while the session still starts.
        session.returnedToApp()
        val start = session.start()
        gate.open()
        job.join()
        start.join()
        assertEquals(Screen.LOCKED, screen)
        assertEquals(1, gateway.calls.count { it == "restore" })
    }

    @Test
    fun `a new process with someone signed in ignores the callback`() = sessionTest(migrated, otherUser) {
        gateway.codes[CODE] = migrated.name
        gateway.remember(otherUser)
        oauthRequest.save(OAuthRequest.new(OAuthProvider.GITHUB))
        session.handleSignInCallback(callback()).join()
        assertEquals(SignedInUser(otherUser.userId), state.user)
        assertTrue(exchanges().isEmpty())
    }

    @Test
    fun `an error, no usable code, a refused code and no connection each leave the form open with a message`() = sessionTest {
        session.start().join()
        suspend fun assertFails(url: String, text: String) {
            tap().join()
            session.handleSignInCallback(url).join()
            assertEquals(SessionState(Screen.SIGN_IN, signInError = text), state, url)
            assertNull(oauthRequest.load())
        }
        assertFails("com.yidhan.app://auth-callback?error=access_denied&error_description=The+user+denied", SignInErrorText.GENERIC)
        assertFails("com.yidhan.app://auth-callback", SignInErrorText.GENERIC)
        assertTrue(exchanges().isEmpty())
        assertFails(callback(OTHER_CODE), SignInErrorText.GENERIC)
        gateway.signInError = AuthGatewayException(AuthGatewayException.Reason.NETWORK)
        assertFails(callback("77777777-2222-4333-8444-555555555555"), SignInErrorText.NETWORK)
    }

    // The address

    @Test
    fun `only the exact callback address is one`() {
        for (url in listOf(
            "com.yidhan.app2://auth-callback", "yidhan://auth-callback", "https://auth-callback", "https://yidhan.vercel.app/",
            "com.yidhan.app://auth-callback-evil", "com.yidhan.app://auth-callback.example.test", "com.yidhan.app://auth", "com.yidhan.app://",
            "com.yidhan.app://auth-callback/x", "com.yidhan.app://auth-callback//",
            "com.yidhan.app://auth-callback:443", "com.yidhan.app://auth-callback:", "com.yidhan.app://someone@auth-callback",
            "com.yidhan.app:auth-callback", "com.yidhan.app:/auth-callback", "",
        )) assertEquals(OAuthCallback.Parsed.NotTheCallback, OAuthCallback.parse("$url?code=$CODE"), url)
        assertEquals(CODE, assertIs<OAuthCallback.Parsed.Code>(OAuthCallback.parse("com.yidhan.app://auth-callback/?code=$CODE")).value)
    }

    @Test
    fun `an error, two codes or an odd code is not a code`() {
        for (rest in listOf(
            "", "?", "?code", "?code=", "?state=abc", "?code=$CODE&code=$CODE", "?code=short", "?code=has%20a%20space%20inside",
            "?code=${"a".repeat(513)}", "#code=$CODE", "#access_token=fake",
            "?error=access_denied", "?error_code=x", "?code=$CODE&error_description=x", "?code=$CODE#error=server_error",
        )) assertEquals(OAuthCallback.Parsed.Failed, OAuthCallback.parse("com.yidhan.app://auth-callback$rest"), rest)
    }

    @Test
    fun `the challenge is the one RFC 7636 gives, and every sign-in has its own verifier`() {
        // RFC 7636, appendix B.
        val example = OAuthRequest(OAuthProvider.GOOGLE, "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        assertEquals("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", example.challenge)
        val (one, two) = List(2) { OAuthRequest.new(OAuthProvider.GOOGLE) }
        assertNotEquals(one.verifier, two.verifier)
        assertTrue(Regex("[A-Za-z0-9_-]{43,128}").matches(one.verifier))
        assertTrue(one.verifier !in one.toString())
    }
}
