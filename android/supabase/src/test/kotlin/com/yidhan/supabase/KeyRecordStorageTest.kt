package com.yidhan.supabase

import android.content.Context
import com.yidhan.core.biometric.FakeBiometricStore
import com.yidhan.core.library.noteId
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.session.UnlockNotice
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.GET_USER
import com.yidhan.supabase.RecordingServer.Companion.VAULTS
import com.yidhan.supabase.RecordingServer.Companion.readVault
import com.yidhan.supabase.RecordingServer.Companion.LOGOUT
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import com.yidhan.supabase.RecordingServer.Companion.SIGN_IN
import java.io.File
import java.io.IOException
import java.security.ProviderException
import java.util.concurrent.ConcurrentHashMap
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The copy of the key records on the phone, over a Keystore in memory, and an unlock from it over the
 * real gateway. Which unlocks may use it is in `OfflineUnlockTest`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class KeyRecordStorageTest {
    private val context get() = RuntimeEnvironment.getApplication()
    private val preferences get() = context.getSharedPreferences("key-records", Context.MODE_PRIVATE)
    private val account = webAccount("migrated")
    private val server = RecordingServer(account)
    private val setting = TestAccountSetting(account.userId)

    /** As a new process makes it. */
    private val storage get() = PreferencesKeyRecordStorage(context)
    private val gateway by lazy { server.gateway(PreferencesSessionStorage(context)) }

    private val onDisk get() = File(context.dataDir, "shared_prefs/key-records.xml").takeIf(File::exists)?.readText().orEmpty()

    @BeforeTest
    fun reset() {
        FakeKeystore.reset()
        preferences.edit().clear().commit()
    }

    private suspend fun AppSession.unlockNow() = unlock(account.passphrase.toCharArray()).join()

    /** Waits for what the session does on the side: it stores the copy without holding up the unlock. */
    private suspend fun settled() = currentCoroutineContext().job.children.toList().joinAll()

    /** Signed in and unlocked once, then the app is started again without a connection. */
    private fun offline(body: suspend CoroutineScope.(AppSession) -> Unit) = runBlocking {
        val first = appSession(gateway, keyRecords = storage)
        first.start().join()
        first.signIn(account.name, PASSWORD).join()
        first.unlockNow()
        assertEquals(Screen.UNLOCKED, first.state.value.screen)
        settled()
        assertNotNull(storage.load())
        first.lock()
        var isOnline = false
        server.before = { if (!isOnline) throw IOException("fake") }
        val session = appSession(gateway, keyRecords = storage)
        session.start().join()
        session.unlockNow()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        isOnline = true
        body(session)
    }

    // The server is asked first

    @Test
    fun `after an offline unlock every kind of request first asks about the account`() {
        val user = account.userId
        val kinds = mapOf<String, suspend () -> Any?>(
            "a pull" to { gateway.pullServer(user, setting)!!.noteIds() },
            "a send" to { gateway.noteWriteServer(user, setting)!!.note(noteId(1)) },
            "a letter" to { gateway.letterServer(user, setting)!!.letter(noteId(1)) },
            "a read of the whole library" to { gateway.notePuller.pull(user) },
            "a backup" to { gateway.accountExportReader.read(user) },
            "the migration level" to { gateway.schemaVersionReader.read() },
            "a deletion request" to { gateway.deletion.status(user) },
        )
        server.deletionAllowed = true
        for ((name, ask) in kinds) {
            reset()
            offline {
                val before = server.lines.size
                // The server in memory does not know every table a backup reads. The order is what counts.
                val _ = runCatching { ask() }
                val lines = server.lines.drop(before)
                assertEquals(readVault(account), lines.first(), name)
                assertTrue(lines.size > 1, name)
                // Once is enough.
                val again = server.lines.size
                gateway.schemaVersionReader.read()
                assertEquals(1, server.lines.size - again, name)
                assertEquals(emptyList(), server.violations, name)
            }
        }
    }

    /** Both requests of the read go around the gate, or the first contact would wait for itself. */
    @Test
    fun `a first contact that finds no row asks the auth server too, and sends nothing after it`() = offline { session ->
        server.account(account.name).vault = null
        val records = storage.load()
        val before = server.lines.size
        val failure = withTimeout(20.seconds) { runCatching { gateway.pullServer(account.userId, setting)!!.noteIds() }.exceptionOrNull() }
        assertTrue(failure is SyncFailureException && failure.failure.noAnswer, "$failure")
        assertEquals(listOf(readVault(account), GET_USER), server.lines.drop(before))
        settled()
        // The account has a key, and not in the table. The notes stay open, and the copy as it was.
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertEquals(records, storage.load())
    }

    @Test
    fun `the copy holds no revision and no recovery wrap`() = runBlocking<Unit> {
        val holder = RecoveryVector.account
        val server = RecordingServer(holder)
        val session = appSession(server.gateway(MemoryStorage()), keyRecords = storage)
        session.start().join()
        session.signIn(holder.name, PASSWORD).join()
        settled()
        val copy = Json.parseToJsonElement(assertNotNull(storage.load())).jsonObject
        assertEquals(setOf("version", "userId", "records"), copy.keys)
        val records = copy.getValue("records").jsonObject
        assertEquals(setOf("encryption_salt", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version", "vault"), records.keys)
        assertFalse("recoveryWrap" in records.getValue("vault").jsonObject)
        assertFalse("revision" in copy.toString())
    }

    @Test
    fun `while the server does not answer about the account, nothing else is asked`() = offline { session ->
        val before = server.lines.size
        server.script(VAULTS, Scripted.NoConnection, Scripted.Reply(500), Scripted.NoConnection)
        val pull = assertNotNull(gateway.pullServer(account.userId, setting))
        repeat(2) {
            val failure = runCatching { pull.noteIds() }.exceptionOrNull()
            assertTrue(failure is SyncFailureException && failure.failure.noAnswer, "$failure")
        }
        // No answer about the database's level either, which leaves writes as they were.
        assertEquals(SchemaVersionRead.Nothing, gateway.schemaVersionReader.read())
        assertEquals(List(3) { readVault(account) }, server.lines.drop(before))
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
    }

    @Test
    fun `the live stream asks before it hands over the token`() = runBlocking<Unit> {
        var asked = 0
        val sessions = AuthSessions(AuthApi(assertNotNull(SupabaseConfiguration.of(RecordingServer.HOST, "fake-anon-key")), server.engine), MemoryStorage()) { server.nowSeconds }
        sessions.beforeRequests = {
            asked++
            throw AuthGatewayException(AuthGatewayException.Reason.NETWORK)
        }
        assertTrue(runCatching { SyncRequests(sessions, account.userId).accessToken() }.exceptionOrNull() is SyncFailureException)
        assertEquals(1, asked)
        assertEquals(emptyList(), server.lines)
    }

    @Test
    fun `a vault that changed on another device locks the app at the first pull`() = offline { session ->
        val stored = server.account(account.name)
        val row = checkNotNull(stored.vault)
        stored.vault = JsonObject(row + ("vault" to JsonObject(row.getValue("vault").jsonObject + ("wrappedKey" to JsonNull))))
        val _ = runCatching { gateway.pullServer(account.userId, setting)!!.noteIds() }
        assertEquals(Screen.LOCKED, session.state.value.screen)
        assertEquals(UnlockNotice.Message(UnlockCopy.CHANGED_ELSEWHERE), session.state.value.unlockNotice)
        assertNull(session.keyHolder.keys)
        settled()
        assertNull(storage.load())
        assertFalse(preferences.contains("sealed_records"))
    }

    @Test
    fun `an unlock with a connection sends what it always did`() = runBlocking<Unit> {
        val session = appSession(gateway, keyRecords = storage)
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        session.unlockNow()
        settled()
        gateway.schemaVersionReader.read()
        session.signOut().join()
        assertEquals(listOf(SIGN_IN, readVault(account), readVault(account), GET_USER, "GET /rest/v1/schema_version?select=version", LOGOUT), server.lines)
        assertFalse(REFRESH in server.lines)
    }

    @Test
    fun `a Keystore that fails at one launch deletes nothing, and the next launch opens without a connection`() = offline {
        FakeKeystore.before = { throw ProviderException("fake") }
        val biometrics = FakeBiometricStore().apply { stored = "the fingerprint key" }
        val failed = appSession(server.gateway(PreferencesSessionStorage(context)), keyRecords = storage, biometrics = biometrics)
        failed.start().join()
        settled()
        assertEquals(Screen.SIGN_IN, failed.state.value.screen)
        assertEquals("the fingerprint key", biometrics.stored)
        assertTrue(preferences.contains("sealed_records"))

        FakeKeystore.before = {}
        server.before = { throw IOException("fake") }
        val next = appSession(server.gateway(PreferencesSessionStorage(context)), keyRecords = storage)
        next.start().join()
        next.unlockNow()
        assertEquals(Screen.UNLOCKED, next.state.value.screen)
    }

    // The text on the phone

    @Test
    fun `it opens after a new start, has a key of its own, and nothing of it can be read on the disk`() = runBlocking<Unit> {
        gateway.signIn(account.name, PASSWORD)
        storage.save("fake records")
        assertEquals("fake records", storage.load())
        assertEquals(setOf("yidhan-session", "yidhan-key-records"), FakeKeystore.keys.keys.toSet())
        assertTrue(onDisk.isNotEmpty())
        assertFalse("fake" in onDisk)
        // A sign-in that goes does not take this key, nor the other way round.
        PreferencesSessionStorage(context).delete()
        assertEquals("fake records", storage.load())
        gateway.signIn(account.name, PASSWORD)
        storage.delete()
        assertTrue(PreferencesSessionStorage(context).load() is Unsealed.Text)
    }

    @Test
    fun `a delete leaves neither the text nor the key, also when the Keystore fails`() = runBlocking<Unit> {
        storage.save("fake records")
        storage.delete()
        assertNull(storage.load())
        assertFalse(preferences.contains("sealed_records"))
        assertTrue(FakeKeystore.keys.isEmpty())
        storage.save("fake records")
        FakeKeystore.before = { throw ProviderException("fake") }
        storage.delete()
        assertFalse(preferences.contains("sealed_records"))
    }

    @Test
    fun `what cannot be sealed is not stored, and the copy before it goes`() = runBlocking<Unit> {
        storage.save("old")
        FakeKeystore.before = { throw ProviderException("fake") }
        storage.save("new")
        FakeKeystore.before = {}
        assertNull(storage.load())
        assertFalse(preferences.contains("sealed_records"))
    }

    @Test
    fun `a lost key and a Keystore that fails are no copy, and never setup`() {
        val breaks = mapOf<String, () -> Unit>(
            "the key is gone" to { FakeKeystore.keys.remove("yidhan-key-records") },
            "the Keystore fails" to { FakeKeystore.before = { throw ProviderException("fake") } },
            "the text is damaged" to { preferences.edit().putString("sealed_records", "AAAA").commit() },
        )
        for ((name, breakIt) in breaks) {
            reset()
            offline { session ->
                session.lock()
                breakIt()
                server.script(VAULTS, Scripted.NoConnection)
                session.unlockNow()
                assertEquals(Screen.LOCKED, session.state.value.screen, name)
                assertEquals(UnlockNotice.Message(UnlockCopy.NETWORK), session.state.value.unlockNotice, name)
            }
        }
    }

    @Test
    fun `the Keystore is never used on the caller's thread, and many at once leave one that opens`() = runBlocking<Unit> {
        val main = Thread.currentThread()
        val used = ConcurrentHashMap.newKeySet<Thread>()
        FakeKeystore.before = { used += Thread.currentThread() }
        storage.save("0")
        storage.load()
        storage.delete()
        assertFalse(main in used)
        assertTrue(used.isNotEmpty())
        List(8) { number -> launch(Dispatchers.Default) { repeat(10) { storage.save("$number") } } }.joinAll()
        assertNotNull(storage.load())
        assertEquals(1, FakeKeystore.keys.size)
    }
}
