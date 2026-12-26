package com.yidhan.app.biometric

import android.content.Intent
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.app.MainActivity
import com.yidhan.app.YidhanApplication
import com.yidhan.app.crypto.NativeArgon2
import com.yidhan.core.biometric.BiometricAvailability
import com.yidhan.core.biometric.BiometricItemInfo
import com.yidhan.core.biometric.BiometricRead
import com.yidhan.core.biometric.BiometricStop
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import java.security.GeneralSecurityException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.SecretKey
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assume.assumeTrue

/**
 * The real Keystore and the real prompt. Needs an emulator with a fingerprint, and something that
 * touches its sensor: run `android/scripts/fingerprint-test.sh`, which also runs these in the
 * order they need. The key and the passphrase are fake.
 */
class KeystoreBiometricStoreTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as YidhanApplication
    private val store = KeystoreBiometricStore(app, app.biometricPrompter)
    private val info = BiometricItemInfo(checkNotNull(LowercaseUuid.parse("0a0b0c0d-1111-4222-8333-444455556666")), keyCheckVersion = 3)

    /** The same key in every run. */
    private fun fakeKey(): MasterKey =
        PassphraseBytes("a fake passphrase").use { KeyDerivation(NativeArgon2()).legacyMasterKey(it, ByteArray(16) { 5 }) }

    private fun hardwareKeys(): List<String> =
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.aliases().toList().filter { it.startsWith("yidhan-biometric-") }

    /** On the main thread, over the app, for at most a minute. */
    private fun <R> inApp(body: suspend () -> R): R = runBlocking(Dispatchers.Main) { withTimeout(60_000) { body() } }

    private suspend fun turnOn(mayStore: () -> Boolean = { true }) = store.store(fakeKey(), info, mayStore)

    @BeforeTest
    fun openTheApp() {
        assumeTrue("Set up a fingerprint first", store.availability() == BiometricAvailability.AVAILABLE)
        instrumentation.startActivitySync(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    @Test
    fun storesOpensAndDeletes() {
        store.delete()
        assertEquals(BiometricStop.CANCELLED, inApp { turnOn { false } })
        assertFalse(store.hasItem(info.userId))
        assertEquals(emptyList(), hardwareKeys())

        assertNull(inApp { turnOn() })
        assertTrue(store.hasItem(info.userId))
        val name = hardwareKeys().single()
        val read = assertIs<BiometricRead.Opened>(inApp { store.read(info.userId) })
        assertTrue(read.keys.sameKeyAs(fakeKey()))
        assertEquals(info, read.info)

        // Turned on again: one key at a time.
        assertNull(inApp { turnOn() })
        assertTrue(hardwareKeys().single() != name)

        // Without a match the hardware refuses.
        val key = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.getKey(hardwareKeys().single(), null) as SecretKey
        assertFailsWith<GeneralSecurityException> {
            Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }.doFinal(ByteArray(64))
        }

        store.delete()
        assertFalse(store.hasItem(info.userId))
        assertEquals(emptyList(), hardwareKeys())
        assertEquals(BiometricRead.Gone, inApp { store.read(info.userId) })
    }

    /** The next two run in processes of their own. */
    @Test
    fun step1Stores() = assertNull(inApp { turnOn() })

    @Test
    fun step2OpensAfterAColdStart() {
        val read = assertIs<BiometricRead.Opened>(inApp { store.read(info.userId) })
        assertTrue(read.keys.sameKeyAs(fakeKey()))
    }

    /** After a second fingerprint was added. */
    @Test
    fun step3ANewFingerprintDestroyedTheKey() {
        assertTrue(store.hasItem(info.userId))
        assertEquals(BiometricRead.Gone, inApp { store.read(info.userId) })
        store.delete()
        assertEquals(emptyList(), hardwareKeys())
    }

    @Test
    fun tmpSensorNumber() {
        val manager = app.getSystemService("fingerprint")
        error("AUTHID " + manager.javaClass.getMethod("getAuthenticatorId").invoke(manager))
    }
}
