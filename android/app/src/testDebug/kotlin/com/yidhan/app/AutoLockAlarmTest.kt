package com.yidhan.app

import android.app.AlarmManager
import android.os.Looper
import android.os.SystemClock
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.FakeDeletion
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.vaultDerivation
import com.yidhan.core.vault.webAccount
import java.time.Duration
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowSystemClock

private val account = webAccount("migrated")

/** The app, with an account in memory in place of a Supabase project. */
class AutoLockTestApplication : YidhanApplication() {
    override val session: AppSession by lazy {
        val store = account.store()
        val gateway = object : AuthGateway {
            override val metadataReader = store
            override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
            override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
            override val deletion = FakeDeletion()
            override suspend fun restoreSession() = SignedInUser(account.userId)
            override suspend fun signIn(email: String, password: String) = SignedInUser(account.userId)
            override fun authorizeUrl(request: OAuthRequest) = error("not used")
            override suspend fun signIn(code: String, request: OAuthRequest) = error("not used")
            override suspend fun signOut() = Unit
        }
        AppSession(
            gateway, CoroutineScope(Dispatchers.Main.immediate), PassphraseUnlock(vaultDerivation)::unlock,
            { SystemClock.elapsedRealtime().milliseconds }, { vaultDerivation },
        )
    }
}

/** The vault locks while the app is in the background, not when it comes back. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], application = AutoLockTestApplication::class)
@Suppress("DEPRECATION") // ScheduledAlarm has no other way to its type and its intent.
class AutoLockAlarmTest {
    private val app = RuntimeEnvironment.getApplication() as AutoLockTestApplication
    private val session = app.session
    private val alarms = shadowOf(app.getSystemService(AlarmManager::class.java))
    private val observer = AutoLockObserver(session, app)
    private val owner = object : LifecycleOwner {
        override val lifecycle: Lifecycle get() = error("not used")
    }

    private fun finish(job: Job) {
        val end = System.nanoTime() + 30_000_000_000
        while (!job.isCompleted) {
            check(System.nanoTime() < end) { "timed out" }
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(5)
        }
    }

    private fun unlock() {
        finish(session.start())
        finish(session.unlock(account.passphrase.toCharArray()))
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
    }

    @Test
    fun `no alarm is set while nothing is open, and coming back clears one`() {
        finish(session.start())
        assertEquals(Screen.LOCKED, session.state.value.screen)
        observer.onStop(owner)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        observer.onStart(owner)
        unlock()
        observer.onStop(owner)
        assertEquals(1, alarms.scheduledAlarms.size)
        observer.onStart(owner)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
    }

    @Test
    fun `the alarm wipes the key with the app still in the background`() {
        unlock()
        val key = assertNotNull(session.keyHolder.keys)
        val left = SystemClock.elapsedRealtime()
        observer.onStop(owner)
        val alarm = alarms.scheduledAlarms.single()
        assertEquals(AlarmManager.ELAPSED_REALTIME_WAKEUP, alarm.type)
        assertTrue(alarm.isAllowWhileIdle)
        assertEquals(left + 1.hours.inWholeMilliseconds, alarm.triggerAtMs)

        // Through the manifest and the receiver, as Android sends it.
        ShadowSystemClock.advanceBy(Duration.ofMinutes(59))
        assertNotNull(alarm.operation).send()
        shadowOf(Looper.getMainLooper()).idle()
        assertFalse(key.isWiped)
        ShadowSystemClock.advanceBy(Duration.ofMinutes(1))
        assertNotNull(alarm.operation).send()
        shadowOf(Looper.getMainLooper()).idle()
        assertTrue(key.isWiped)
        assertEquals(Screen.LOCKED, session.state.value.screen)
    }
}
