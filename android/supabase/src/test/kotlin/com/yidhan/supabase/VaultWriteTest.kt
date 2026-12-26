package com.yidhan.supabase

import com.yidhan.core.crypto.hex
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.RecoveryCopy
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.GET_USER
import com.yidhan.supabase.RecordingServer.Companion.LOGOUT
import com.yidhan.supabase.RecordingServer.Companion.PUT_USER
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject

/** The session's writes at the wire: the follow-ups of an unlock, and a recovery's new passphrase. */
class VaultWriteTest {
    private class Setup(val scope: CoroutineScope, val account: AccountVector, val server: RecordingServer, val session: AppSession) {
        val puts get() = server.requests.filter { it.line == PUT_USER }.map { Json.parseToJsonElement(it.body).jsonObject.getValue("data").jsonObject.keys }

        suspend fun unlock(passphrase: String = account.passphrase) = session.unlock(passphrase.toCharArray()).join()
        suspend fun settled() = scope.coroutineContext.job.children.toList().joinAll()

        suspend fun recover() {
            session.useRecoveryKey()
            session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
            assertEquals(Screen.NEW_PASSPHRASE, session.state.value.screen)
        }

        suspend fun save() = RecoveryVector.newPassphrase.let { session.saveNewPassphrase(it.toCharArray(), it.toCharArray()).join() }

        fun assertNoSecretSent(vararg more: String) {
            for (request in server.requests) for (secret in secretSpellings(account) + more) {
                assertTrue(secret !in request.body && secret !in request.headers && secret !in request.line, "$request carries a secret")
            }
        }
    }

    private fun writeTest(account: AccountVector, body: suspend Setup.() -> Unit) = runBlocking {
        val server = RecordingServer(account).apply { writesAllowed = true }
        val session = appSession(server.gateway())
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        Setup(this, account, server, session).body()
        assertEquals(emptyList(), server.violations)
    }

    @Test
    fun `an old account is upgraded and migrated once, and no secret is sent`() = writeTest(webAccount("unmigrated-v1-key-check")) {
        unlock()
        settled()
        assertEquals(listOf(setOf("encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version"), setOf("vault")), puts)
        session.lock()
        unlock()
        settled()
        assertEquals(2, puts.size)
        assertEquals(account.masterKeyHex, session.keyHolder.keys?.hex())
        assertNoSecretSent()
    }

    @Test
    fun `a sign-out while the migration reads sends no write`() = writeTest(webAccount("unmigrated")) {
        val reading = CompletableDeferred<Unit>()
        val answer = CompletableDeferred<Unit>()
        server.before = {
            // The setup check, the unlock, then the migration.
            if (it.line == GET_USER && server.lines.count { line -> line == GET_USER } == 3) {
                reading.complete(Unit)
                answer.await()
            }
        }
        unlock()
        reading.await()
        val signOut = session.signOut()
        answer.complete(Unit)
        signOut.join()
        settled()
        assertEquals(emptyList(), puts)
        assertEquals(LOGOUT, server.lines.last())
        assertEquals(account.metadata, server.account(account.name).metadata)
    }

    @Test
    fun `a recovery sends one write, after the new passphrase, and never the recovery key`() = writeTest(RecoveryVector.account) {
        recover()
        assertEquals(emptyList(), puts)
        assertNull(session.keyHolder.keys)
        save()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(account.masterKeyHex, session.keyHolder.keys?.hex())
        assertEquals(listOf(setOf("vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version")), puts)
        val stored = server.account(account.name).metadata.getValue("vault").jsonObject
        assertEquals(account.metadata.getValue("vault").jsonObject["recoveryWrap"], stored["recoveryWrap"])
        val key = RecoveryVector.recoveryKeyText
        assertNoSecretSent(key, key.replace("-", ""), RecoveryVector.newPassphrase)
        session.lock()
        unlock(RecoveryVector.newPassphrase)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
    }

    @Test
    fun `a lost answer keeps the keys back until a retry finds the write`() = writeTest(RecoveryVector.account) {
        recover()
        server.script(PUT_USER, Scripted.LoseTheAnswer)
        save()
        assertEquals(RecoveryCopy.MAY_NOT_HAVE_SAVED, session.state.value.newPassphraseError)
        assertNull(session.keyHolder.keys)
        // Offline now. The first write may be there, so it does not say that nothing changed.
        server.script(GET_USER, Scripted.NoConnection)
        save()
        assertEquals(RecoveryCopy.MAY_NOT_HAVE_SAVED, session.state.value.newPassphraseError)
        save()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(1, puts.size)
    }

    @Test
    fun `no connection before the write says that nothing changed`() = writeTest(RecoveryVector.account) {
        recover()
        server.script(GET_USER, Scripted.NoConnection)
        save()
        assertEquals(RecoveryCopy.OFFLINE, session.state.value.newPassphraseError)
        assertNull(session.keyHolder.keys)
        assertEquals(emptyList(), puts)
    }
}
