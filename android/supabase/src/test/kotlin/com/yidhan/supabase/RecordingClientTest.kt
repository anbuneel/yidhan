package com.yidhan.supabase

import com.yidhan.core.crypto.hex
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.SignInErrorText
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnlockNotice
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.GET_USER
import com.yidhan.supabase.RecordingServer.Companion.LOGOUT
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import com.yidhan.supabase.RecordingServer.Companion.SIGN_IN
import com.yidhan.supabase.RecordingServer.Companion.VAULTS
import com.yidhan.supabase.RecordingServer.Companion.readVault
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking

private const val WRONG = "not the passphrase 1"
private val migrated get() = webAccount("migrated")
private val other get() = webAccount("migrated-other-user")

/** The app's session over the real gateway, with every request recorded. */
class RecordingClientTest {
    /** Waits for what the session does on the side. */
    private suspend fun CoroutineScope.settled() = coroutineContext.job.children.toList().joinAll()

    private suspend fun AppSession.signInAs(account: AccountVector) {
        start().join()
        signIn(account.name, PASSWORD).join()
    }

    private suspend fun AppSession.unlockWith(passphrase: String) = unlock(passphrase.toCharArray()).join()

    private val AppSession.screen get() = state.value.screen
    private val AppSession.notice get() = (state.value.unlockNotice as? UnlockNotice.Message)?.text

    // It never writes

    @Test
    fun `sign-in, unlock, lock and sign-out send no write`() {
        // A current account, one with a recovery key, and vaults this build cannot open or read.
        for (name in listOf(
            "migrated", "migrated-with-recovery-wrap", "malformed-vault-valid-legacy", "unsupported-vault-valid-legacy", "damaged-wrap-valid-legacy",
        )) runBlocking {
            val account = webAccount(name)
            val server = RecordingServer(account)
            val storage = MemoryStorage()
            val session = appSession(server.gateway(storage))
            session.signInAs(account)
            assertEquals(Screen.LOCKED, session.screen)
            session.unlockWith(WRONG)
            assertEquals(Screen.LOCKED, session.screen, "$name with a wrong passphrase")
            assertNull(session.keyHolder.keys)
            session.unlockWith(account.passphrase)
            assertEquals(Screen.UNLOCKED, session.screen, name)
            assertEquals(account.masterKeyHex, session.keyHolder.keys?.hex(), name)
            settled()
            session.lock()
            assertNull(session.keyHolder.keys)
            session.unlockWith(account.passphrase)
            settled()
            session.signOut().join()
            assertNull(session.keyHolder.keys)
            assertNull(storage.text)

            assertEquals(emptyList(), server.violations)
            // Sign-in, the setup check, three unlock reads, logout. And for each unlock, whether older apps
            // know that this account has a key, which they do. Nothing else.
            val read = readVault(account)
            assertEquals(listOf(SIGN_IN, read, read, read, GET_USER, read, GET_USER, LOGOUT), server.lines, name)
            assertEquals(account.metadata, server.account(name).vault)
        }
    }

    @Test
    fun `a write from the real client is a violation`() = runBlocking {
        val server = RecordingServer(migrated)
        val gateway = server.gateway()
        gateway.signIn(migrated.name, PASSWORD)
        val store = gateway.metadataStore(migrated.userId) { true }
        store.readAccount()
        assertFailsWith<AuthGatewayException> { store.writeMetadata(migrated.metadata.pick("encryption_key_check_iv")) }
        assertTrue(server.violations.single().startsWith("PATCH /rest/v1/account_vaults?"))
    }

    @Test
    fun `the passphrase and the key never leave the phone`() = runBlocking {
        val server = RecordingServer(migrated)
        val session = appSession(server.gateway())
        session.signInAs(migrated)
        session.unlockWith(WRONG)
        session.unlockWith(migrated.passphrase)
        val spellings = secretSpellings(migrated)
        session.signOut().join()
        for (request in server.requests) for (secret in spellings + WRONG) {
            assertTrue(secret !in request.body && secret !in request.headers && secret !in request.line, "$request carries a secret")
        }
    }

    // The session survives passing trouble, and only that

    @Test
    fun `a stored session restores to the unlock screen, and a sign-out leaves none`() = runBlocking {
        val server = RecordingServer(migrated)
        val storage = MemoryStorage()
        appSession(server.gateway(storage)).signInAs(migrated)
        val relaunched = appSession(server.gateway(storage))
        relaunched.start().join()
        assertEquals(Screen.LOCKED, relaunched.screen)
        relaunched.unlockWith(migrated.passphrase)
        assertEquals(Screen.UNLOCKED, relaunched.screen)
        relaunched.signOut().join()
        val again = appSession(server.gateway(storage))
        again.start().join()
        assertEquals(Screen.SIGN_IN, again.screen)
    }

    @Test
    fun `an unreadable stored session is no session`() = runBlocking {
        for (text in listOf("", "not json", "{}", """{"access_token":"a","refresh_token":"b","expires_at":"soon","user_id":"x"}""")) {
            assertNull(RecordingServer().gateway(MemoryStorage(text)).restoreSession(), text)
        }
    }

    @Test
    fun `an expired session refreshes once and stores the new tokens`() = runBlocking {
        val server = RecordingServer(migrated)
        val storage = MemoryStorage()
        server.gateway(storage).signIn(migrated.name, PASSWORD)
        val before = storage.text
        server.nowSeconds += RecordingServer.LIFETIME - 29
        val session = appSession(server.gateway(storage))
        session.start().join()
        session.unlockWith(migrated.passphrase)
        assertEquals(Screen.UNLOCKED, session.screen)
        settled()
        assertEquals(listOf(SIGN_IN, REFRESH, readVault(migrated), readVault(migrated), GET_USER), server.lines)
        assertNotEquals(before, storage.text)
        assertTrue("refresh-2" in assertNotNull(storage.text))
    }

    @Test
    fun `trouble that passes never signs out`() {
        val troubles = listOf(408, 429, 500, 502, 503).map { Scripted.Reply(it, "over_request_rate_limit") } + Scripted.NoConnection
        for (trouble in troubles) runBlocking {
            val server = RecordingServer(migrated)
            val storage = MemoryStorage()
            server.gateway(storage).signIn(migrated.name, PASSWORD)
            val stored = storage.text
            server.nowSeconds += RecordingServer.LIFETIME
            server.script(REFRESH, trouble, trouble, trouble) // Launch, the setup check, the unlock.
            val session = appSession(server.gateway(storage))
            session.start().join()
            assertEquals(Screen.LOCKED, session.screen)
            session.unlockWith(migrated.passphrase)
            assertEquals(if (trouble is Scripted.NoConnection) UnlockCopy.NETWORK else UnlockCopy.GENERIC, session.notice)
            assertEquals(stored, storage.text)
            // Then the trouble passes.
            session.unlockWith(migrated.passphrase)
            assertEquals(Screen.UNLOCKED, session.screen)
        }
    }

    @Test
    fun `a refresh the server refuses for good signs out`() = runBlocking {
        val server = RecordingServer(migrated)
        val storage = MemoryStorage()
        server.gateway(storage).signIn(migrated.name, PASSWORD)
        server.nowSeconds += RecordingServer.LIFETIME
        server.revoke(migrated.name)
        val session = appSession(server.gateway(storage))
        session.start().join()
        assertEquals(Screen.SIGN_IN, session.screen)
        assertNull(storage.text)
        assertEquals(listOf(SIGN_IN, REFRESH), server.lines)
    }

    @Test
    fun `a refused token is refreshed once before anyone is signed out`() = runBlocking {
        val server = RecordingServer(migrated)
        val storage = MemoryStorage()
        val session = appSession(server.gateway(storage))
        session.signInAs(migrated)
        server.revoke(migrated.name, accessOnly = true)
        session.unlockWith(migrated.passphrase)
        assertEquals(Screen.UNLOCKED, session.screen)
        settled()
        val read = readVault(migrated)
        assertEquals(listOf(SIGN_IN, read, read, REFRESH, read, GET_USER), server.lines)

        // Signed out on another device: the refresh is refused too.
        session.lock()
        server.revoke(migrated.name)
        session.unlockWith(migrated.passphrase)
        assertEquals(Screen.SIGN_IN, session.screen)
        assertNull(storage.text)

        // A token made a moment ago is refused.
        session.signIn(migrated.name, PASSWORD).join()
        server.script(VAULTS, Scripted.Reply(401), Scripted.Reply(401))
        session.unlockWith(migrated.passphrase)
        assertEquals(Screen.SIGN_IN, session.screen)
        assertNull(storage.text)
    }

    @Test
    fun `a late refusal for a signed-out user leaves the next user's session alone`() = runBlocking {
        val server = RecordingServer(migrated, other)
        val storage = MemoryStorage()
        val session = appSession(server.gateway(storage))
        session.signInAs(migrated)
        val arrived = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        server.before = { request ->
            if (request.table == VAULTS && !arrived.isCompleted) {
                arrived.complete(Unit)
                release.await()
            }
        }
        val unlock = session.unlock(migrated.passphrase.toCharArray())
        arrived.await()
        session.signOut().join()
        session.signIn(other.name, PASSWORD).join()
        val stored = assertNotNull(storage.text)
        release.complete(Unit)
        unlock.join()
        assertEquals(other.userId, session.state.value.user?.id)
        assertEquals(Screen.LOCKED, session.screen)
        assertEquals(stored, storage.text)
        assertNull(session.keyHolder.keys)
    }

    // Sign-out

    @Test
    fun `a sign-out with no connection still signs this phone out`() = runBlocking {
        val server = RecordingServer(migrated)
        val storage = MemoryStorage()
        val session = appSession(server.gateway(storage))
        session.signInAs(migrated)
        server.script(LOGOUT, Scripted.NoConnection)
        session.signOut().join()
        assertNull(storage.text)
        assertEquals(Screen.SIGN_IN, session.screen)
    }

    @Test
    fun `a sign-out with an expired token refreshes it, so the server ends the session`() = runBlocking {
        val server = RecordingServer(migrated)
        val storage = MemoryStorage()
        val gateway = server.gateway(storage)
        gateway.signIn(migrated.name, PASSWORD)
        server.nowSeconds += RecordingServer.LIFETIME
        gateway.signOut()
        assertEquals(listOf(SIGN_IN, REFRESH, LOGOUT), server.lines)
        assertEquals("Bearer access-2", server.requests.last().authorization)
        assertNull(storage.text)
        gateway.signOut()
        assertEquals(3, server.lines.size, "signed out already: nothing to send")
    }

    // Sign-in errors

    @Test
    fun `sign-in errors show the web's words`() = runBlocking {
        val server = RecordingServer(migrated)
        val session = appSession(server.gateway())
        session.start().join()
        session.signIn(migrated.name, "wrong").join()
        assertEquals(SignInErrorText.INVALID_CREDENTIALS, session.state.value.signInError)
        for ((reply, text) in listOf(
            Scripted.Reply(400, "email_not_confirmed", "Email not confirmed") to SignInErrorText.EMAIL_NOT_CONFIRMED,
            Scripted.Reply(429, "over_request_rate_limit", "Request rate limit reached") to SignInErrorText.RATE_LIMITED,
            Scripted.Reply(500, "unexpected_failure", "pq: internal detail") to SignInErrorText.GENERIC,
            Scripted.PretendOnly to SignInErrorText.GENERIC,
            Scripted.NoConnection to SignInErrorText.NETWORK,
        )) {
            server.script(SIGN_IN, reply)
            session.signIn(migrated.name, PASSWORD).join()
            assertEquals(text, session.state.value.signInError)
            assertEquals(Screen.SIGN_IN, session.screen)
        }
    }

    // Configuration

    @Test
    fun `only a bare host name and a key are a configuration`() {
        assertNotNull(SupabaseConfiguration.of(" abcd.supabase.co ", "key"))
        for ((host, key) in listOf(
            "" to "key", "abcd.supabase.co" to " ", "https://abcd.supabase.co" to "key", "abcd.supabase.co/x" to "key",
            "localhost" to "key", ".supabase.co" to "key", "a@b.co" to "key", "YOUR_PROJECT_REF.supabase.co" to "key",
        )) assertNull(SupabaseConfiguration.of(host, key), host)
    }
}
