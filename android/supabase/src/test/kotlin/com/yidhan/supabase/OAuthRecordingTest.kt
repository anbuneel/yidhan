package com.yidhan.supabase

import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.SignInErrorText
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.EXCHANGE
import com.yidhan.supabase.RecordingServer.Companion.LOGOUT
import com.yidhan.supabase.RecordingServer.Companion.readVault
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Google and GitHub sign-in through the real gateway, against the auth server in memory. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class OAuthRecordingTest {
    private val account = webAccount("migrated")
    private val other = webAccount("migrated-other-user")
    private val server = RecordingServer(account, other)
    private val storage = MemoryStorage()

    @Test
    fun `a code from someone else's sign-in signs nobody in`() = runBlocking {
        val session = appSession(server.gateway(storage))
        session.start().join()
        var url = ""
        session.signIn(OAuthProvider.GOOGLE) { url = it; true }.join()
        // Another app starts its own sign-in, as its own user, and sends this app the callback.
        val theirs = OAuthRequest.new(OAuthProvider.GOOGLE)
        session.handleSignInCallback(server.browse(server.gateway().authorizeUrl(theirs), other.name)).join()
        assertEquals(Screen.SIGN_IN, session.state.value.screen)
        assertEquals(SignInErrorText.GENERIC, session.state.value.signInError)
        assertNull(storage.text)
        // That ended the sign-in, so its own callback is ignored now.
        session.handleSignInCallback(server.browse(url, account.name)).join()
        assertEquals(listOf(EXCHANGE), server.lines)
    }

    @Test
    fun `a sign-in is one exchange and the setup read, and writes nothing`() {
        for (provider in OAuthProvider.entries) runBlocking {
            val server = RecordingServer(account)
            val storage = MemoryStorage()
            val session = appSession(server.gateway(storage))
            session.start().join()
            var url = ""
            session.signIn(provider) { url = it; true }.join()
            assertTrue("provider=${provider.id}&" in url)
            assertTrue(server.lines.isEmpty())
            val callback = server.browse(url, account.name)
            session.handleSignInCallback(callback).join()
            assertEquals(Screen.LOCKED, session.state.value.screen)
            assertEquals(listOf(EXCHANGE, readVault(account)), server.lines)
            assertNotNull(storage.text)

            session.unlock(account.passphrase.toCharArray()).join()
            assertEquals(Screen.UNLOCKED, session.state.value.screen)
            session.signOut().join()
            assertEquals(LOGOUT, server.lines.last())
            assertNull(storage.text)
            assertTrue(server.violations.isEmpty())
        }
    }

    @Test
    fun `the verifier outlives the process, and is off the disk once the callback comes or the reader gives up`() = runBlocking {
        val context = RuntimeEnvironment.getApplication()
        fun stored() = PreferencesOAuthRequestStore(context).load()
        val before = appSession(server.gateway(storage), oauthRequest = PreferencesOAuthRequestStore(context))
        before.start().join()
        var url = ""
        before.signIn(OAuthProvider.GITHUB) { url = it; true }.join()
        val verifier = assertNotNull(stored()).verifier
        assertTrue(verifier !in url)

        val after = appSession(server.gateway(storage), oauthRequest = PreferencesOAuthRequestStore(context))
        after.handleSignInCallback(server.browse(url, account.name)).join()
        assertEquals(Screen.LOCKED, after.state.value.screen)
        assertNull(stored())

        after.signOut().join()
        after.signIn(OAuthProvider.GOOGLE) { true }.join()
        assertNotNull(stored())
        after.returnedToApp()
        assertNull(stored())
        val file = context.dataDir.walk().filter { it.isFile && it.name == "auth.xml" }.singleOrNull()
        assertTrue(file == null || "oauth" !in file.readText())
    }
}
