package com.yidhan.app.session

import android.app.KeyguardManager
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.supabase.KeystoreSeal
import com.yidhan.supabase.Unsealed
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import org.junit.Assume.assumeFalse

/** The stored sign-in's key in the real Keystore, which the JVM does not have. The text is fake. */
class KeystoreSealDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val keyguard = instrumentation.targetContext.getSystemService(KeyguardManager::class.java)

    // Not the app's own key.
    private val seal = KeystoreSeal("yidhan-session-test")

    @BeforeTest
    @AfterTest
    fun forget() {
        seal.forget()
        KeystoreSeal("yidhan-session-other").forget()
    }

    @Test
    fun opensWhatItSealedUntilItsKeyIsGone() {
        val text = "fake sign-in ".repeat(400)
        val start = SystemClock.elapsedRealtime()
        val sealed = assertNotNull(seal.seal(text))
        val made = SystemClock.elapsedRealtime()
        assertEquals(Unsealed.Text(text), seal.open(sealed))
        Log.i("SEAL-TIMING", "a new key and a seal: ${made - start} ms, open: ${SystemClock.elapsedRealtime() - made} ms")
        assertFalse("fake" in sealed)
        // As the next process does.
        assertEquals(Unsealed.Text(text), KeystoreSeal("yidhan-session-test").open(sealed))

        assertNotNull(KeystoreSeal("yidhan-session-other").seal("other"))
        assertEquals(Unsealed.Nothing, KeystoreSeal("yidhan-session-other").open(sealed), "another key opened it")
        assertEquals(Unsealed.Nothing, seal.open(sealed.dropLast(8)), "a damaged text opened")
        assertEquals(Unsealed.Nothing, seal.open("not base64"))
        seal.forget()
        assertEquals(Unsealed.Nothing, seal.open(sealed), "it opened without its key")
        assertNotNull(seal.seal(text))
        assertEquals(Unsealed.Nothing, seal.open(sealed), "a new key opened it")
    }

    /**
     * The background send reads and refreshes the sign-in then. CI's image for the newer Android is a
     * slim one made for tests ("atd"), which takes no PIN, so there this runs on API 28 only.
     */
    @Test
    fun worksWhileThePhoneIsLocked() {
        val image = "${Build.PRODUCT} ${Build.FINGERPRINT}"
        assumeFalse("$image takes no PIN", Build.PRODUCT.startsWith("sdk_slim"))
        val sealed = assertNotNull(seal.seal("fake"))
        val resealed: String
        shell("locksettings set-pin $PIN")
        try {
            shell("input keyevent ${KeyEvent.KEYCODE_POWER}")
            assertTrue(waitFor { keyguard.isDeviceLocked }, "the phone did not lock: has a PIN ${keyguard.isDeviceSecure}, $image")
            assertEquals(Unsealed.Text("fake"), seal.open(sealed))
            // And with a key that is made now, after a refresh that found the old one broken.
            seal.forget()
            resealed = assertNotNull(seal.seal("again"))
            assertEquals(Unsealed.Text("again"), seal.open(resealed))
            assertTrue(keyguard.isDeviceLocked, "the phone did not stay locked")
        } finally {
            shell("locksettings clear --old $PIN")
            shell("input keyevent ${KeyEvent.KEYCODE_WAKEUP}")
            shell("wm dismiss-keyguard")
        }
        // A swipe screen can stay. No other test here needs it gone.
        assertTrue(waitFor { !keyguard.isDeviceSecure }, "the PIN is still set")
        assertEquals(Unsealed.Text("again"), seal.open(resealed), "the key went with the PIN")
    }

    private fun waitFor(isSo: () -> Boolean): Boolean {
        repeat(100) {
            if (isSo()) return true
            Thread.sleep(100)
        }
        return false
    }

    /** Runs [command] as adb would, to its end. */
    private fun shell(command: String) {
        val output = instrumentation.uiAutomation.executeShellCommand(command)
        ParcelFileDescriptor.AutoCloseInputStream(output).bufferedReader().use { Log.i("SHELL", "$command: ${it.readText()}") }
    }

    private companion object {
        const val PIN = "1111"
    }
}
