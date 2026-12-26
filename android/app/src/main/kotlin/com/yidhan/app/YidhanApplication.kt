package com.yidhan.app

import android.app.Application
import android.content.Context
import android.os.SystemClock
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import com.yidhan.app.crypto.NativeArgon2
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.session.AppSession
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.supabase.PreferencesSessionStorage
import com.yidhan.supabase.SupabaseAuthGateway
import com.yidhan.supabase.SupabaseConfiguration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.withContext

/** Holds the session for as long as the process lives, so turning the phone does not lock it. */
open class YidhanApplication : Application() {
    /** On the main thread, like everything in [AppSession]. */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** Made on first use: loading the native library takes time. */
    private val argon2 by lazy { KeyDerivation(NativeArgon2()) }

    private suspend fun derivation() = withContext(Dispatchers.Default) { argon2 }

    /** Open, so a test can put its own in. */
    open val session: AppSession by lazy {
        AppSession(
            gateway = SupabaseConfiguration.of(BuildConfig.SUPABASE_HOST, BuildConfig.SUPABASE_ANON_KEY)
                ?.let { SupabaseAuthGateway(it, PreferencesSessionStorage(this)) },
            scope = scope,
            unlocker = { passphrase, reader -> PassphraseUnlock(derivation()).unlock(passphrase, reader) },
            // Counts while the phone sleeps, and does not move when the clock is set.
            now = { SystemClock.elapsedRealtime().milliseconds },
            derivation = ::derivation,
        )
    }

    override fun onCreate() {
        super.onCreate()
        // The whole app, not one activity: turning the phone stops an activity too.
        ProcessLifecycleOwner.get().lifecycle.addObserver(AutoLockObserver(session, this))
    }
}

/** Tells [session] when the app leaves the front and comes back, and sets the alarm that locks it in between. */
internal class AutoLockObserver(private val session: AppSession, private val context: Context) : DefaultLifecycleObserver {
    override fun onStart(owner: LifecycleOwner) {
        AutoLockAlarm.cancel(context)
        session.didBecomeActive()
    }

    override fun onStop(owner: LifecycleOwner) {
        session.didEnterBackground()?.let { AutoLockAlarm.set(context, it) }
    }
}
