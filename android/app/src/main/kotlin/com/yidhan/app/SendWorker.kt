package com.yidhan.app

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.yidhan.app.library.BackgroundSends

/**
 * Sends the changes that wait, with the app in the background or ended (the twin of the iPhone's
 * background task). Android starts the app for it when it has to. It asks for no key, and sends
 * ciphertext only.
 */
class SendWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result =
        if ((applicationContext as YidhanApplication).sendInBackground()) Result.success() else Result.retry()
}

/** One [SendWorker] at a time. It names no account: it sends for whoever is signed in when it runs. */
internal class WorkManagerSends(private val context: Context) : BackgroundSends {
    // Asked for at each use, and made at the first (`YidhanApplication.workManagerConfiguration`).
    private val manager get() = WorkManager.getInstance(context)

    override fun schedule() {
        val online = Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
        // In place of one that waits after a failure, for up to hours.
        manager.enqueueUniqueWork(NAME, ExistingWorkPolicy.REPLACE, OneTimeWorkRequestBuilder<SendWorker>().setConstraints(online).build())
    }

    override fun cancel() {
        manager.cancelUniqueWork(NAME)
    }

    companion object {
        const val NAME = "send"
    }
}

/** Tells [onChange], on the main thread, when the phone comes online and when it goes offline. It can say the same twice. */
internal fun Context.watchNetwork(onChange: (isOnline: Boolean) -> Unit) {
    val networks = getSystemService(ConnectivityManager::class.java) ?: return
    networks.registerDefaultNetworkCallback(
        object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) =
                onChange(capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET))

            override fun onLost(network: Network) = onChange(false)
        },
        Handler(Looper.getMainLooper()),
    )
}
