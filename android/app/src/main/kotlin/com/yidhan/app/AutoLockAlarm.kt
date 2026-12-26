package com.yidhan.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import kotlin.time.Duration

/**
 * Locks the vault while the app is in the background, so the key does not stay in memory until
 * the reader comes back.
 *
 * An alarm and not a timer in the app: Android freezes an app in the background, and a timer's
 * clock stops while the phone sleeps. Android may run it some minutes late, which is why
 * [com.yidhan.core.session.AppSession.didBecomeActive] checks the time as well. If the app was
 * ended meanwhile, the key went with it, and the alarm finds nothing to lock.
 */
class AutoLockAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) =
        (context.applicationContext as YidhanApplication).session.lockWhenDue()

    companion object {
        /** Replaces an alarm already set. */
        fun set(context: Context, after: Duration) = alarms(context).setAndAllowWhileIdle(
            AlarmManager.ELAPSED_REALTIME_WAKEUP,
            SystemClock.elapsedRealtime() + after.inWholeMilliseconds,
            pending(context),
        )

        fun cancel(context: Context) = alarms(context).cancel(pending(context))

        private fun alarms(context: Context) = context.getSystemService(AlarmManager::class.java)

        private fun pending(context: Context): PendingIntent =
            PendingIntent.getBroadcast(context, 0, Intent(context, AutoLockAlarm::class.java), PendingIntent.FLAG_IMMUTABLE)
    }
}
