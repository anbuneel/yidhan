package com.yidhan.supabase

import com.yidhan.core.crypto.hex
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.RecoveryKeyState
import com.yidhan.core.session.RecoveryKitState
import com.yidhan.core.session.SetupCopy
import com.yidhan.core.session.SetupState.Step
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnlockNotice
import com.yidhan.core.vault.MovedMarker
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.PUT_USER
import com.yidhan.supabase.RecordingServer.Companion.VAULTS
import com.yidhan.supabase.RecordingServer.Companion.WRITE_VAULT
import java.io.File
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Setting up a new account at the wire, with the storage the app uses. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class AccountSetupTest {
    private val account = webAccount("no-salt")
    private val storage get() = PreferencesSessionStorage(RuntimeEnvironment.getApplication())

    private class Setup(val scope: CoroutineScope, val server: RecordingServer, val session: AppSession) {
        suspend fun settled() = scope.coroutineContext.job.children.toList().joinAll()

        val state get() = session.setup.state.value
        val puts get() = server.requests.filter { it.isVaultWrite }

        /** With a passphrase of the reader's own. Returns it and the recovery key, which is typed back by [save]. */
        suspend fun toConfirm(): Pair<String, String> {
            val own = "fake supabase passphrase 09"
            session.setup.usePassphrase(own.toCharArray(), own.toCharArray()).join()
            session.setup.confirmRecoveryKey()
            return own to assertNotNull(state.recoveryKey)
        }

        suspend fun save(key: String) = session.setup.save(key).join()
    }

    private fun setupTest(body: suspend Setup.() -> Unit) = runBlocking {
        FakeKeystore.reset()
        val server = RecordingServer(account).apply { writesAllowed = true }
        val session = appSession(server.gateway(storage))
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        assertEquals(Screen.SET_UP, session.state.value.screen)
        Setup(this, server, session).body()
        assertEquals(emptyList(), server.violations)
    }

    @Test
    fun `one write, and neither the passphrase, the recovery key nor K is sent or stored`() = setupTest {
        val (passphrase, key) = toConfirm()
        assertEquals(emptyList(), puts)
        save(key)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(
            setOf("encryption_salt", "encryption_version", "vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version"),
            Json.parseToJsonElement(puts.single().body).jsonObject.also { assertEquals(setOf("data"), it.keys) }.getValue("data").jsonObject.keys,
        )

        val master = assertNotNull(session.keyHolder.keys)
        val k = master.hex().chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val halves = listOf(k, k.copyOf(32), k.copyOfRange(32, 64))
        val secrets = listOf(passphrase, key, key.replace("-", "")) +
            halves.flatMap { listOf(Base64.getEncoder().encodeToString(it).trimEnd('='), it.joinToString("") { byte -> "%02x".format(byte) }) }
        for (request in server.requests) for (secret in secrets) {
            assertTrue(secret !in request.body && secret !in request.headers && secret !in request.line, "$request carries a secret")
        }
        val files = RuntimeEnvironment.getApplication().dataDir.walk().filter(File::isFile).associateWith { it.readText(Charsets.ISO_8859_1) }
        assertTrue(files.values.any { "sealed_session" in it }, "the scan does not see the stored sign-in")
        for ((file, text) in files) for (secret in secrets) assertTrue(secret !in text, "${file.name} holds a secret")

        settled()
        session.lock()
        session.unlock(passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(1, puts.size)
        // An older app now finds a key, and offers no setup.
        settled()
        assertEquals(MovedMarker.fields, server.account(account.name).metadata)
        assertEquals(1, server.lines.count { it == PUT_USER })
    }

    @Test
    fun `the six words go without a recovery key, which can be made straight after`() = setupTest {
        session.setup.showSuggestion()
        val words = assertNotNull(state.suggestion).split("-")
        session.setup.useSuggestion().join()
        session.setup.saveWithWords(state.wordPositions.map { words[it] }).join()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(RecoveryKeyState.ABSENT, session.state.value.recoveryKeyState)
        assertFalse("recoveryWrap" in puts.single().body)
        session.recoveryKit.open(fromSettings = false).join()
        val key = assertNotNull(session.recoveryKit.state.value.recoveryKey)
        session.recoveryKit.keySaved()
        session.recoveryKit.save(key).join()
        assertEquals(RecoveryKitState(), session.recoveryKit.state.value)
        assertEquals(RecoveryKeyState.PRESENT, session.state.value.recoveryKeyState)
        for (request in server.requests) assertTrue(key !in request.body && key.replace("-", "") !in request.body)
        session.lock()
        session.useRecoveryKey()
        session.unlockWithRecoveryKey(key).join()
        assertEquals(Screen.NEW_PASSPHRASE, session.state.value.screen)
    }

    @Test
    fun `an account another device set up during the save is not written over`() = setupTest {
        val (_, key) = toConfirm()
        val other = webAccount("migrated").metadata
        server.before = {
            // The setup has read an empty account, both its table and its user_metadata.
            if (it.isVaultWrite) server.account(account.name).vault = other
        }
        save(key)
        assertEquals(1, puts.size)
        assertEquals(other, server.account(account.name).vault)
        assertEquals(Screen.LOCKED, session.state.value.screen)
        assertNull(session.keyHolder.keys)
    }

    @Test
    fun `a lost answer is not called unsent, and the retry finds the write`() = setupTest {
        val (_, key) = toConfirm()
        server.script(VAULTS, Scripted.NoConnection)
        save(key)
        assertEquals(SetupCopy.OFFLINE, state.error)
        server.script(WRITE_VAULT, Scripted.LoseTheAnswer)
        save(key)
        assertEquals(SetupCopy.NOT_SAVED_YET, state.error)
        assertNull(session.keyHolder.keys)
        save(key)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(1, puts.size)
    }

    @Test
    fun `no marker before the row is stored, and a lost one follows at the next unlock`() = setupTest {
        val (passphrase, key) = toConfirm()
        server.script(WRITE_VAULT, Scripted.Reply(500))
        save(key)
        settled()
        assertEquals(SetupCopy.NOT_SAVED_YET, state.error)
        assertFalse(PUT_USER in server.lines)
        server.script(PUT_USER, Scripted.NoConnection)
        save(key)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        settled()
        assertEquals(JsonObject(emptyMap()), server.account(account.name).metadata)
        session.lock()
        session.unlock(passphrase.toCharArray()).join()
        settled()
        assertEquals(MovedMarker.fields, server.account(account.name).metadata)
    }

    @Test
    fun `an account an old app set up during the save is not set up a second time`() = setupTest {
        val (_, key) = toConfirm()
        val other = webAccount("migrated").metadata
        server.before = { if (it.isVaultWrite) server.account(account.name).metadata = other }
        save(key)
        settled()
        assertEquals(Screen.LOCKED, session.state.value.screen)
        assertNull(server.account(account.name).vault)
        assertEquals(other, server.account(account.name).metadata)
        session.unlock(webAccount("migrated").passphrase.toCharArray()).join()
        assertEquals(UnlockNotice.Message(UnlockCopy.KEY_NOT_IN_TABLE), session.state.value.unlockNotice)
    }
}
