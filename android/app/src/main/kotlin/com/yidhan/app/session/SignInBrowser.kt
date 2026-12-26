package com.yidhan.app.session

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.browser.customtabs.CustomTabsIntent
import androidx.core.net.toUri
import com.yidhan.app.MainActivity
import com.yidhan.app.YidhanApplication

/**
 * Opens a provider's sign-in in a Custom Tab over the app. False when the phone has no browser.
 *
 * The tab is ephemeral, as the iPhone's sheet is: it shares no cookies with the browser and
 * keeps none, so after a sign-out the next person is asked which account to use. A browser that
 * does not know the setting opens a normal tab.
 */
internal fun Context.openSignInTab(url: String): Boolean = try {
    CustomTabsIntent.Builder()
        .setShowTitle(true)
        .setShareState(CustomTabsIntent.SHARE_STATE_OFF)
        .setEphemeralBrowsingEnabled(true)
        .build()
        .launchUrl(this, url.toUri())
    true
} catch (_: ActivityNotFoundException) {
    false
}

/**
 * Receives `OAuthCallback.URL` from the browser, hands it to the session and shows the app.
 *
 * An activity of its own, so [MainActivity] can keep Android's default launch mode. With
 * `singleTask`, opening the app from its icon would close the browser tab, and a reader who
 * went to another app for a two-factor code would lose the sign-in.
 */
class SignInCallbackActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Before the main screen resumes, which ends a sign-in that has no callback yet.
        intent.dataString?.let { (application as YidhanApplication).session.handleSignInCallback(it) }
        // Closes the browser tab above the main screen and keeps the screen under it.
        startActivity(
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        )
        finish()
    }
}
