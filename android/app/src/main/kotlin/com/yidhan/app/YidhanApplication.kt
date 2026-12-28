package com.yidhan.app

import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import androidx.core.content.edit
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import androidx.work.Configuration
import com.yidhan.app.biometric.BiometricPrompter
import com.yidhan.app.biometric.KeystoreBiometricStore
import com.yidhan.app.crypto.NativeArgon2
import com.yidhan.app.library.LibraryTools
import com.yidhan.app.library.SyncServers
import com.yidhan.app.library.SyncedNotes
import com.yidhan.app.settings.PreferencesSettings
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.Library
import com.yidhan.core.session.AppSession
import com.yidhan.core.settings.AppSettings
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.ClientVersionFloorStorage
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.supabase.PreferencesKeyRecordStorage
import com.yidhan.supabase.PreferencesOAuthRequestStore
import com.yidhan.supabase.PreferencesSessionStorage
import com.yidhan.supabase.SupabaseAuthGateway
import com.yidhan.supabase.SupabaseConfiguration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Holds the session for as long as the process lives, so turning the phone does not lock it. */
open class YidhanApplication : Application(), Configuration.Provider {
    /** On the main thread, like everything in [AppSession]. */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** Made on first use: loading the native library takes time. */
    private val argon2 by lazy { NativeArgon2() }
    private val keyDerivation by lazy { KeyDerivation(argon2) }

    private suspend fun derivation() = withContext(Dispatchers.Default) { keyDerivation }

    private val gateway by lazy {
        SupabaseConfiguration.of(BuildConfig.SUPABASE_HOST, BuildConfig.SUPABASE_ANON_KEY)
            ?.let { SupabaseAuthGateway(it, PreferencesSessionStorage(this)) }
    }

    val biometricPrompter = BiometricPrompter()

    private val clientVersionGate by lazy {
        ClientVersionGate(
            clientVersion = BuildConfig.VERSION_CODE,
            storage = PreferencesClientVersionFloorStorage(this),
        )
    }

    /** Open, so a test can put its own in. */
    open val session: AppSession by lazy {
        AppSession(
            server = gateway,
            scope = scope,
            unlocker = { passphrase, reader -> PassphraseUnlock(derivation()).unlock(passphrase, reader) },
            // Counts while the phone sleeps, and does not move when the clock is set.
            now = { SystemClock.elapsedRealtime().milliseconds },
            derivation = ::derivation,
            autoLockAfter = { settings.autoLock(it).after },
            oauthRequest = PreferencesOAuthRequestStore(this),
            biometrics = KeystoreBiometricStore(this, biometricPrompter),
            keyRecords = PreferencesKeyRecordStorage(this),
            accountData = { notes },
            clientVersionGate = clientVersionGate,
        )
    }

    /** The open vault's notes. Here for the same reason, and gone from memory when it locks. */
    val library: Library by lazy { Library(session, gateway?.notePuller, scope, device = notes).also { notes?.library = it } }

    /** The notes on this device, for the account that may edit. Null when the build has no Supabase project. */
    private val notes: SyncedNotes? by lazy {
        gateway?.let { gateway ->
            fun servers(user: LowercaseUuid): SyncServers? {
                return SyncServers(
                    gateway.pullServer(user, testAccount) ?: return null,
                    gateway.noteWriteServer(user, testAccount) ?: return null,
                    gateway.liveServer(user, testAccount) ?: return null,
                    gateway.letterServer(user, testAccount) ?: return null,
                )
            }
            SyncedNotes(
                this, session.keyHolder, testAccount, scope, ::servers, gateway.schemaVersionReader, ::isOnline,
                isSignedIn = { session.state.value.user?.id == it }, WorkManagerSends(this),
                clientVersion = gateway.clientVersionReader,
                clientVersionGate = clientVersionGate,
            ).also { notes ->
                watchNetwork { isOnline ->
                    if (isOnline) session.connectionReturned()
                    notes.connectionChanged(isOnline)
                }
            }
        }
    }

    /**
     * Sends what waits for whoever is signed in, with the vault as it is: [SendWorker] runs it, and so
     * does each return to the front, because a crash leaves no work behind. False when some of it still
     * waits.
     */
    suspend fun sendInBackground(): Boolean = withContext(Dispatchers.Main.immediate) {
        val notes = notes ?: return@withContext true
        session.start().join()
        val user = session.state.value.user ?: return@withContext true
        notes.sendInBackground(user.id)
    }

    /** WorkManager starts at its first use, and not with the app: the manifest takes its own start out. */
    override val workManagerConfiguration get() = Configuration.Builder().build()

    val settings by lazy { AppSettings(PreferencesSettings(this)) }
    val tools by lazy { LibraryTools(this, library, settings, scope, gateway?.accountExportReader, { argon2 }, notes) }

    /** The one account that may edit, for `EditingPermission` and the local store. */
    val testAccount = TestAccountSetting.of(BuildConfig.TEST_ACCOUNT_USER_ID)

    override fun onCreate() {
        super.onCreate()
        registerActivityLifecycleCallbacks(SecureWindows)
        // The whole app, not one activity: turning the phone stops an activity too.
        ProcessLifecycleOwner.get().lifecycle.addObserver(AutoLockObserver(session, this))
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) {
                notes?.enterFront()
                scope.launch { sendInBackground() }
            }

            override fun onStop(owner: LifecycleOwner) {
                notes?.leaveFront()
            }
        })
    }
}

/** Whether there is a network at all. It can still lead nowhere, which a request then finds out. */
internal fun Context.isOnline(): Boolean {
    val networks = getSystemService(ConnectivityManager::class.java) ?: return true
    return networks.getNetworkCapabilities(networks.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
}

/** Persists a confirmed outdated `min_android_version` floor across restarts. Holds one integer only. */
internal class PreferencesClientVersionFloorStorage(context: Context) : ClientVersionFloorStorage {
    private val preferences = context.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    override fun readFloor(): Int? {
        if (!preferences.contains(KEY)) return null
        val value = preferences.getInt(KEY, 0)
        return value.takeIf { it >= 1 }
    }

    override fun writeFloor(minVersion: Int?) {
        preferences.edit {
            if (minVersion != null && minVersion >= 1) putInt(KEY, minVersion) else remove(KEY)
        }
    }

    private companion object {
        const val FILE = "yidhan_client_version"
        const val KEY = "min_android_version_floor"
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
