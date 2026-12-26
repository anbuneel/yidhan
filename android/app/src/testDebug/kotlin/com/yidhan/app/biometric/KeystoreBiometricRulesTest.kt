package com.yidhan.app.biometric

import android.app.Application
import android.os.Bundle
import android.security.keystore.KeyProperties
import androidx.activity.ComponentActivity
import androidx.biometric.AuthenticationRequest
import androidx.biometric.AuthenticationRequest.Biometric
import androidx.biometric.BiometricPrompt
import com.yidhan.core.biometric.BiometricStop
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What the Keystore is asked for, and the prompt's life. The Keystore itself is on a device only:
 * `KeystoreBiometricStoreTest`.
 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], application = Application::class)
class KeystoreBiometricRulesTest {
    @Test
    @Config(sdk = [28])
    fun `on Android 9 each use of the key needs its own match, and a new fingerprint destroys it`() {
        val spec = biometricKeySpec("a-key")
        assertTrue(spec.isUserAuthenticationRequired)
        assertTrue(spec.isInvalidatedByBiometricEnrollment)
        assertEquals(-1, spec.userAuthenticationValidityDurationSeconds)
    }

    @Test
    @Config(sdk = [35])
    fun `on newer phones the same, and never the phone's PIN`() {
        val spec = biometricKeySpec("a-key")
        assertTrue(spec.isUserAuthenticationRequired)
        assertTrue(spec.isInvalidatedByBiometricEnrollment)
        assertEquals(0, spec.userAuthenticationValidityDurationSeconds)
        assertEquals(KeyProperties.AUTH_BIOMETRIC_STRONG, spec.userAuthenticationType)
    }

    @Test
    fun `leaving the prompt says nothing, and too many tries does`() {
        val cancelled = listOf(
            BiometricPrompt.ERROR_USER_CANCELED, BiometricPrompt.ERROR_CANCELED, BiometricPrompt.ERROR_NEGATIVE_BUTTON, BiometricPrompt.ERROR_TIMEOUT,
        )
        for (code in cancelled) assertEquals(BiometricStop.CANCELLED, biometricStop(code))
        for (code in listOf(BiometricPrompt.ERROR_LOCKOUT, BiometricPrompt.ERROR_LOCKOUT_PERMANENT)) assertEquals(BiometricStop.LOCKED_OUT, biometricStop(code))
        for (code in listOf(BiometricPrompt.ERROR_HW_UNAVAILABLE, BiometricPrompt.ERROR_VENDOR, 999)) assertEquals(BiometricStop.FAILED, biometricStop(code))
    }

    private val request = AuthenticationRequest.biometricRequest("Fake", Biometric.Fallback.CustomOption("Cancel")) {}
    private val scope = CoroutineScope(Dispatchers.Unconfined)

    private fun BiometricPrompter.showing() = scope.async(start = CoroutineStart.UNDISPATCHED) { show(request) }

    @Test
    fun `no prompt behind the app, over a closed screen or over another prompt`() {
        val prompter = BiometricPrompter()
        assertNull(prompter.showing().getCompleted())
        val activity = Robolectric.buildActivity(ComponentActivity::class.java)
        prompter.attach(activity.get())
        activity.create()
        assertNull(prompter.showing().getCompleted())
        activity.start().resume()
        val first = prompter.showing()
        assertFalse(first.isCompleted)
        assertNull(prompter.showing().getCompleted())
        // Closed for good: the wait ends, and so does the unlock that waits for it.
        activity.pause().stop().destroy()
        assertNull(first.getCompleted())
        assertNull(prompter.showing().getCompleted())
    }

    /** Attaches in `onCreate`, as `MainActivity` does. */
    class PromptingActivity : ComponentActivity() {
        override fun onCreate(savedInstanceState: Bundle?) {
            super.onCreate(savedInstanceState)
            prompter.attach(this)
        }

        companion object {
            var prompter = BiometricPrompter()
        }
    }

    /** On Robolectric's Android 9 a prompt ends at once, because that phone has no sensor. */
    @Test
    @Config(sdk = [35])
    fun `a prompt outlives a turn of the phone`() {
        PromptingActivity.prompter = BiometricPrompter()
        val activity = Robolectric.buildActivity(PromptingActivity::class.java).setup()
        val old = activity.get()
        val shown = PromptingActivity.prompter.showing()
        activity.recreate()
        assertTrue(activity.get() !== old)
        assertFalse(shown.isCompleted)
    }
}
