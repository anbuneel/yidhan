package com.yidhan.supabase

import com.yidhan.core.crypto.hex
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.SetupCopy
import com.yidhan.core.session.SetupState.Step
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.GET_USER
import com.yidhan.supabase.RecordingServer.Companion.PUT_USER
import java.io.File
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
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

    private class Setup(val server: RecordingServer, val session: AppSession) {
        val state get() = session.setup.state.value
        val puts get() = server.requests.filter { it.line == PUT_USER }

        /** Takes the suggestion. Returns it and the recovery key, which is typed back by [save]. */
        suspend fun toConfirm(): Pair<String, String> {
            session.setup.showSuggestion()
            val suggestion = assertNotNull(state.suggestion)
            session.setup.useSuggestion().join()
            session.setup.confirmRecoveryKey()
            return suggestion to assertNotNull(state.recoveryKey)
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
        Setup(server, session).body()
        assertEquals(emptyList(), server.violations)
    }

    @Test
    fun `one write, and neither the passphrase, the recovery key nor K is sent or stored`() = setupTest {
        val (passphrase, key) = toConfirm()
        assertEquals(emptyList(), puts)
        save(key)
        session.setup.open()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(
            setOf("encryption_salt", "encryption_version", "vault", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version"),
            Json.parseToJsonElement(puts.single().body).jsonObject.getValue("data").jsonObject.keys,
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

        session.lock()
        session.unlock(passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(1, puts.size)
    }

    @Test
    fun `an account another device set up during the save is not written over`() = setupTest {
        val (_, key) = toConfirm()
        val other = webAccount("migrated").metadata
        val reads = server.lines.count { it == GET_USER }
        server.before = {
            // The setup has read an empty account. The store's own read finds the other device's.
            if (it.line == GET_USER && server.lines.count { line -> line == GET_USER } == reads + 2) server.account(account.name).metadata = other
        }
        save(key)
        assertEquals(emptyList(), puts)
        assertEquals(other, server.account(account.name).metadata)
        assertEquals(Screen.LOCKED, session.state.value.screen)
        assertNull(session.keyHolder.keys)
    }

    @Test
    fun `a lost answer is not called unsent, and the retry finds the write`() = setupTest {
        val (_, key) = toConfirm()
        server.script(GET_USER, Scripted.NoConnection)
        save(key)
        assertEquals(SetupCopy.OFFLINE, state.error)
        server.script(PUT_USER, Scripted.LoseTheAnswer)
        save(key)
        assertEquals(SetupCopy.NOT_SAVED_YET, state.error)
        assertNull(session.keyHolder.keys)
        save(key)
        assertEquals(Step.DONE, state.step)
        assertEquals(1, puts.size)
    }
}
