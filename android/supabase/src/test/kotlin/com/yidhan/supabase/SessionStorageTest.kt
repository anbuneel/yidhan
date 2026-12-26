package com.yidhan.supabase

import android.content.Context
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AccountData
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.UnsentWork
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import java.io.File
import java.security.InvalidKeyException
import java.security.ProviderException
import java.util.concurrent.ConcurrentHashMap
import kotlin.concurrent.thread
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The stored sign-in, over a Keystore in memory that can lose its key or fail. Every token is fake. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class SessionStorageTest {
    private val context get() = RuntimeEnvironment.getApplication()
    private val preferences get() = context.getSharedPreferences("auth", Context.MODE_PRIVATE)
    private val account = webAccount("migrated")
    private val server = RecordingServer(account)

    /** As a new process makes it. */
    private val storage get() = PreferencesSessionStorage(context)

    /** What the last version of the app stored after a sign-in. */
    private val plain by lazy {
        val memory = MemoryStorage()
        runBlocking { server.gateway(memory).signIn(account.name, PASSWORD) }
        checkNotNull(memory.text)
    }

    private val SessionStorage.text get() = (load() as? Unsealed.Text)?.value

    private fun storePlain() = check(preferences.edit().putString("session", plain).commit())

    private val onDisk get() = File(context.dataDir, "shared_prefs/auth.xml").takeIf(File::exists)?.readText().orEmpty()

    private fun assertNothingReadable() {
        for (word in listOf("access-", "refresh-", account.userId.value)) assertFalse(word in onDisk, "$word is on disk")
        assertFalse(preferences.contains("session"))
    }

    @BeforeTest
    fun reset() = FakeKeystore.reset()

    // Where it must not sign out, or leave anything

    @Test
    fun `an update from a plain sign-in keeps it, and the plain copy is gone`() = runBlocking {
        storePlain()
        val session = appSession(server.gateway(storage))
        session.start().join()
        assertEquals(Screen.LOCKED to account.userId, session.state.value.screen to session.state.value.user?.id)
        assertNothingReadable()
        // And at the launch after it.
        assertEquals(plain, storage.text)
    }

    @Test
    fun `an update on a phone whose Keystore fails keeps the reader in for now, and the plain copy goes too`() {
        storePlain()
        FakeKeystore.before = { throw ProviderException("fake") }
        assertEquals(plain, storage.text)
        assertNothingReadable()
        assertNull(storage.text)
    }

    @Test
    fun `a Keystore that is busy for a moment signs nobody out`() {
        storage.save("fake")
        var failures = 2
        FakeKeystore.before = { if (failures-- > 0) throw ProviderException("fake") }
        assertEquals("fake", storage.text)
    }

    @Test
    fun `a Keystore that is busy at the first launch after the update costs nobody the sign-in`() {
        storePlain()
        var failures = 3
        FakeKeystore.before = { if (failures-- > 0) throw ProviderException("fake") }
        assertEquals(plain, storage.text)
        assertNothingReadable()
        // The next launch.
        assertEquals(plain, storage.text)
    }

    @Test
    fun `a Keystore that fails for longer does not lose what is stored`() {
        storage.save("fake")
        FakeKeystore.before = { throw IllegalStateException("fake") }
        assertEquals(Unsealed.NotNow, storage.load())
        FakeKeystore.before = {}
        assertEquals("fake", storage.text)
    }

    @Test
    fun `a change that ends before its write leaves the last one`() {
        class Ended : Error()
        storage.save("first")
        storePlain()
        val dying = object : SessionSeal by KeystoreSeal() {
            override fun seal(text: String): String? = throw Ended()
        }
        for (change in listOf<(SessionStorage) -> Unit>({ it.load() }, { it.save("second") })) {
            try {
                change(PreferencesSessionStorage(context, dying))
                error("it did not end")
            } catch (_: Ended) {
            }
            assertEquals(plain, preferences.getString("session", null))
        }
        assertEquals(plain, storage.text)
        assertEquals(plain, storage.text)
    }

    @Test
    fun `a key made for a write that never came is used by the next one`() {
        storePlain()
        // The process ended between the two.
        assertNotNull(KeystoreSeal().seal("never stored"))
        assertEquals(plain, storage.text)
        assertNothingReadable()
        assertEquals(1, FakeKeystore.keys.size)
    }

    // "Nothing stored" is not "stored, and it cannot be opened now"

    @Test
    fun `only what will never open is nothing`() {
        assertEquals(Unsealed.Nothing, storage.load())
        storage.save("fake")
        val sealed = checkNotNull(preferences.getString("sealed_session", null))
        for (failing in listOf("load", "get")) {
            FakeKeystore.before = { if (it == failing) throw ProviderException("fake") }
            assertEquals(Unsealed.NotNow, storage.load(), failing)
        }
        FakeKeystore.before = {}
        for (damaged in listOf("", "AAAA", "{not base64}", sealed.dropLast(8))) {
            preferences.edit().putString("sealed_session", damaged).commit()
            assertEquals(Unsealed.Nothing, storage.load(), damaged)
        }
        preferences.edit().putString("sealed_session", sealed).commit()
        assertEquals("fake", storage.text)
        FakeKeystore.keys.clear()
        assertEquals(Unsealed.Nothing, storage.load())
    }

    @Test
    fun `a process whose first try fails is signed in at the next one, and is never told that the session is over`() = runBlocking<Unit> {
        server.gateway(storage).signIn(account.name, PASSWORD)
        val gateway = server.gateway(storage)
        val sent = server.lines.size
        FakeKeystore.before = { throw ProviderException("fake") }
        for (ask in listOf<suspend () -> Any?>({ gateway.restoreSession() }, { gateway.metadataReader.readAccount() })) {
            assertEquals(AuthGatewayException.Reason.SIGN_IN_NOT_READABLE, assertFailsWith<AuthGatewayException> { ask() }.reason)
        }
        assertEquals(sent, server.lines.size)
        FakeKeystore.before = {}
        assertEquals(account.userId, gateway.restoreSession()?.id)
        assertEquals(account.userId, gateway.metadataReader.readAccount().userId)
    }

    // A lost or broken key

    /** The notes on this phone, which a lost sign-in must not touch. */
    private class Notes : AccountData {
        var deletions = 0
        override fun holds(userId: LowercaseUuid) = true
        override suspend fun unsentWork(userId: LowercaseUuid): UnsentWork = UnsentWork.Notes(1)
        override suspend fun delete(userId: LowercaseUuid, evenUnsent: Boolean) {
            deletions++
        }
        override fun accountSetUp() = Unit
    }

    @Test
    fun `without its key the reader is signed out, no note is deleted, and the next sign-in works`() {
        val breaks = mapOf<String, () -> Unit>(
            "the key is gone" to { FakeKeystore.keys.clear() },
            "it is another key" to {
                FakeKeystore.keys.clear()
                checkNotNull(KeystoreSeal().seal("fake"))
            },
            "the Keystore fails" to { FakeKeystore.before = { throw ProviderException("fake") } },
            "the Keystore refuses the key" to { FakeKeystore.before = { if (it == "get") throw InvalidKeyException("fake") } },
            "the Keystore fails in its own way" to { FakeKeystore.before = { throw NullPointerException("fake") } },
            "the text is cut short" to { preferences.edit().putString("sealed_session", "AAAA").commit() },
            "the text is not ours" to { preferences.edit().putString("sealed_session", "{not base64}").commit() },
        )
        for ((name, breakIt) in breaks) runBlocking {
            FakeKeystore.reset()
            preferences.edit().clear().commit()
            server.gateway(storage).signIn(account.name, PASSWORD)
            breakIt()
            val notes = Notes()
            val session = appSession(server.gateway(storage), accountData = { notes })
            session.start().join()
            assertEquals(Screen.SIGN_IN, session.state.value.screen, name)
            assertEquals(0, notes.deletions, name)

            FakeKeystore.before = {}
            session.signIn(account.name, PASSWORD).join()
            assertEquals(Screen.LOCKED, session.state.value.screen, name)
            val next = appSession(server.gateway(storage))
            next.start().join()
            assertEquals(Screen.LOCKED, next.state.value.screen, name)
            assertNothingReadable()
        }
    }

    @Test
    fun `a sign-in that cannot be sealed works until the process ends, and is never written plain`() = runBlocking {
        FakeKeystore.before = { throw ProviderException("fake") }
        val gateway = server.gateway(storage)
        gateway.signIn(account.name, PASSWORD)
        assertEquals(account.userId, gateway.metadataReader.readAccount().userId)
        assertNothingReadable()
        assertFalse(preferences.contains("sealed_session"))
        assertNull(server.gateway(storage).restoreSession())
    }

    @Test
    fun `a key the Keystore no longer takes is replaced at the next write`() {
        storage.save("first")
        val broken = FakeKeystore.keys.values.single()
        FakeKeystore.before = { if (it == "get" && broken in FakeKeystore.keys.values) throw InvalidKeyException("fake") }
        storage.save("second")
        assertEquals("second", storage.text)
        assertNotEquals(broken, FakeKeystore.keys.values.single())
    }

    @Test
    fun `a sign-out leaves neither the sign-in nor the key`() {
        storePlain()
        storage.load()
        storage.delete()
        assertNull(storage.text)
        assertFalse(preferences.contains("sealed_session"))
        assertTrue(FakeKeystore.keys.isEmpty())
        storePlain()
        FakeKeystore.before = { throw ProviderException("fake") }
        storage.delete()
        assertNothingReadable()
    }

    // Two at once

    @Test
    fun `two that refresh at once send the refresh token once, and the new one is stored`() = runBlocking {
        storePlain()
        val gateway = server.gateway(storage)
        server.nowSeconds += 7200
        List(8) { async(Dispatchers.Default) { gateway.metadataReader.readAccount() } }.awaitAll()
        assertEquals(1, server.requests.count { it.line == REFRESH })
        val stored = assertNotNull(AuthSession.fromStored(assertNotNull(storage.text)))
        assertNotEquals("refresh-1", stored.refreshToken)
        assertNothingReadable()
    }

    @Test
    fun `writes and reads from many threads always leave one that opens`() {
        storage.save("0")
        val seen = ConcurrentHashMap.newKeySet<String>()
        List(8) { number ->
            thread {
                repeat(20) {
                    storage.save("$number")
                    seen += storage.text ?: "nothing"
                }
            }
        }.forEach(Thread::join)
        assertFalse("nothing" in seen)
        assertNotNull(storage.text)
        assertEquals(1, FakeKeystore.keys.size)
    }

    @Test
    fun `the Keystore is never used on the caller's thread`() = runBlocking {
        val main = Thread.currentThread()
        val used = ConcurrentHashMap.newKeySet<Thread>()
        FakeKeystore.before = { used += Thread.currentThread() }
        storePlain()
        val gateway = server.gateway(storage)
        gateway.restoreSession()
        server.nowSeconds += 7200
        gateway.metadataReader.readAccount()
        gateway.signOut()
        gateway.signIn(account.name, PASSWORD)
        assertTrue(used.isNotEmpty())
        assertFalse(main in used)
    }

    // The key

    @Test
    fun `the key works while the phone is locked, and nothing but a sign-out ends it`() {
        val spec = sessionKeySpec("a-key")
        assertFalse(spec.isUserAuthenticationRequired)
        assertFalse(spec.isUnlockedDeviceRequired)
        assertNull(spec.keyValidityForOriginationEnd)
        assertNull(spec.keyValidityForConsumptionEnd)
        assertTrue(spec.isRandomizedEncryptionRequired)
        assertEquals(256, spec.keySize)
    }

    @Test
    fun `the same text is never sealed the same way twice`() {
        val seal = KeystoreSeal()
        assertNotEquals(seal.seal("fake"), seal.seal("fake"))
    }
}
