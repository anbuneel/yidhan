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
import com.yidhan.supabase.RecordingServer.Companion.VAULTS
import com.yidhan.supabase.RecordingServer.Companion.WRITE_VAULT
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject

/** The session's writes at the wire: the follow-ups of an unlock, and a recovery's new passphrase. */
class VaultWriteTest {
    private class Setup(val scope: CoroutineScope, val account: AccountVector, val server: RecordingServer, val session: AppSession) {
        /** The fields each write to the row changed. */
        val puts: List<Set<String>> get() {
            val rows = listOf(account.metadata) + server.requests.filter { it.isVaultWrite }.map { Json.parseToJsonElement(it.body).jsonObject.getValue("data").jsonObject }
            return rows.zipWithNext { before, after -> after.keys.filter { after[it] != before[it] }.toSet() }
        }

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
            if (it.table == VAULTS && server.requests.count { sent -> sent.table == VAULTS } == 3) {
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
        assertTrue(LOGOUT in server.lines)
        assertEquals(account.metadata, server.account(account.name).vault)
    }

    @Test
    fun `a sign-out stops the marker for older apps, also when the server does not hear of the sign-out`() = writeTest(webAccount("migrated")) {
        server.account(account.name).metadata = JsonObject(emptyMap())
        val asking = CompletableDeferred<Unit>()
        val answer = CompletableDeferred<Unit>()
        server.before = {
            if (it.line == GET_USER) {
                asking.complete(Unit)
                answer.await()
            }
        }
        unlock()
        asking.await()
        // The token still works then.
        server.script(LOGOUT, Scripted.NoConnection)
        session.signOut().join()
        answer.complete(Unit)
        settled()
        assertFalse(PUT_USER in server.lines)
        assertEquals(JsonObject(emptyMap()), server.account(account.name).metadata)
    }

    @Test
    fun `a token taken before a sign-out is not sent after it`() = writeTest(webAccount("migrated")) {
        // The unlock's own reads are over once the screen is open. What takes a token then is the marker.
        val signedOut = CompletableDeferred<Job>()
        server.onClock = {
            if (session.state.value.screen == Screen.UNLOCKED) signedOut.complete(session.signOut())
        }
        unlock()
        signedOut.await().join()
        settled()
        assertEquals(Screen.SIGN_IN, session.state.value.screen)
        assertEquals(LOGOUT, server.lines.last())
        assertFalse(GET_USER in server.lines)
    }

    @Test
    fun `a recovery sends one write, after the new passphrase, and never the recovery key`() = writeTest(RecoveryVector.account) {
        recover()
        assertEquals(emptyList(), puts)
        assertNull(session.keyHolder.keys)
        save()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(account.masterKeyHex, session.keyHolder.keys?.hex())
        // The version of the retired key check is the same.
        assertEquals(listOf(setOf("vault", "encryption_key_check", "encryption_key_check_iv")), puts)
        val stored = checkNotNull(server.account(account.name).vault).getValue("vault").jsonObject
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
        server.script(WRITE_VAULT, Scripted.LoseTheAnswer)
        save()
        assertEquals(RecoveryCopy.MAY_NOT_HAVE_SAVED, session.state.value.newPassphraseError)
        assertNull(session.keyHolder.keys)
        // Offline now. The first write may be there, so it does not say that nothing changed.
        server.script(VAULTS, Scripted.NoConnection)
        save()
        assertEquals(RecoveryCopy.MAY_NOT_HAVE_SAVED, session.state.value.newPassphraseError)
        save()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(1, puts.size)
    }

    @Test
    fun `a new passphrase never goes over a change another device made meanwhile, and the reader is told`() {
        val changes = mapOf<String, (JsonObject) -> JsonObject>(
            "a new passphrase" to { it + ("wrappedKey" to JsonPrimitive(Base64.getEncoder().encodeToString(ByteArray(80)))) },
            "a new recovery key" to { it + ("recoveryWrap" to JsonObject(it.getValue("recoveryWrap").jsonObject + ("recoveryVersion" to JsonPrimitive(9)))) },
        )
        for ((name, change) in changes) writeTest(RecoveryVector.account) {
            recover()
            val stored = server.account(account.name)
            // Between this device's last read and its write.
            server.before = {
                if (it.isVaultWrite) stored.vault = JsonObject(stored.vault!! + ("vault" to change(stored.vault!!.getValue("vault").jsonObject)))
            }
            save()
            val theirs = JsonObject(account.metadata + ("vault" to change(account.metadata.getValue("vault").jsonObject)))
            assertEquals(theirs, stored.vault, name)
            assertEquals(RecoveryCopy.CHANGED_ELSEWHERE, session.state.value.newPassphraseError, name)
            assertNull(session.keyHolder.keys, name)
            assertEquals(1, puts.size, name)
        }
    }

    private operator fun JsonObject.plus(field: Pair<String, JsonElement>) = JsonObject(toMap() + field)

    @Test
    fun `no connection before the write says that nothing changed`() = writeTest(RecoveryVector.account) {
        recover()
        server.script(VAULTS, Scripted.NoConnection)
        save()
        assertEquals(RecoveryCopy.OFFLINE, session.state.value.newPassphraseError)
        assertNull(session.keyHolder.keys)
        assertEquals(emptyList(), puts)
    }
}
