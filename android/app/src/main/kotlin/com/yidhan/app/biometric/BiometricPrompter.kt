package com.yidhan.app.biometric

import androidx.activity.ComponentActivity
import androidx.biometric.AuthenticationRequest
import androidx.biometric.AuthenticationResult
import androidx.biometric.AuthenticationResultLauncher
import androidx.biometric.registerForAuthenticationResult
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import kotlinx.coroutines.CompletableDeferred

/**
 * Shows Android's prompt over the activity in front. The session outlives any activity, so the
 * wait is here: turning the phone makes a new activity, and the prompt's answer goes on to it.
 */
class BiometricPrompter {
    private class Front(val activity: ComponentActivity, val launcher: AuthenticationResultLauncher)

    private var front: Front? = null
    private var waiting: CompletableDeferred<AuthenticationResult?>? = null

    /** Call from [activity]'s `onCreate`. */
    fun attach(activity: ComponentActivity) {
        val mine = Front(activity, activity.registerForAuthenticationResult { finish(it) })
        front = mine
        activity.lifecycle.addObserver(
            object : DefaultLifecycleObserver {
                override fun onDestroy(owner: LifecycleOwner) {
                    if (front === mine) front = null
                    // Closed for good, so no answer will come.
                    if (!activity.isChangingConfigurations) finish(null)
                }
            },
        )
    }

    private fun finish(result: AuthenticationResult?) {
        waiting?.complete(result)
        waiting = null
    }

    /** Null when no prompt could be shown: the app is not in front, or one is already up. */
    suspend fun show(request: AuthenticationRequest): AuthenticationResult? {
        val shown = front?.takeIf { it.activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED) }
        if (shown == null || waiting != null) return null
        val answer = CompletableDeferred<AuthenticationResult?>().also { waiting = it }
        shown.launcher.launch(request)
        return answer.await()
    }
}
