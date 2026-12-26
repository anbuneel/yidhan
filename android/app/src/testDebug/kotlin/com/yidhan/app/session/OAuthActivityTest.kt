package com.yidhan.app.session

import android.app.Application
import android.content.ActivityNotFoundException
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.MainActivity
import com.yidhan.app.YidhanApplication
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.FakeDeletion
import com.yidhan.core.session.OAuthCallback
import com.yidhan.core.session.OAuthCopy
import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.SessionState
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.session.UnlockCopy
import com.yidhan.core.vault.FakeAccountStore
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

private const val CODE = "11111111-2222-4333-8444-555555555555"

/** The app with an account in memory behind it. */
class OAuthTestApplication : YidhanApplication() {
    val codes = mutableListOf<String>()

    override val session by lazy {
        val account = webAccount("migrated")
        val gateway = object : AuthGateway {
            private val store = FakeAccountStore(account.userId, account.metadata)
            override val metadataReader = store
            override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
            override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
            override val deletion = FakeDeletion()
            override suspend fun restoreSession(): SignedInUser? = null
            override suspend fun signIn(email: String, password: String) = error("not used")
            override fun authorizeUrl(request: OAuthRequest) = "https://auth.example.test/${request.provider.id}"
            override suspend fun signIn(code: String, request: OAuthRequest) = SignedInUser(account.userId).also { codes += code }
            override suspend fun signOut() = Unit
        }
        AppSession(gateway, CoroutineScope(Dispatchers.Main.immediate), { _, _ -> error("not used") }, { 5.seconds }, { error("not used") })
    }
}

/** The browser tab and the callback, through the real activities and manifest. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], application = OAuthTestApplication::class)
class OAuthActivityTest {
    @get:Rule
    val compose = createAndroidComposeRule<MainActivity>()

    private val app get() = ApplicationProvider.getApplicationContext<OAuthTestApplication>()
    private val scenario get() = compose.activityRule.scenario
    private val state get() = app.session.state.value

    private fun tapGoogle(): Intent {
        compose.onNodeWithContentDescription(OAuthCopy.describe(OAuthProvider.GOOGLE)).performClick()
        return assertNotNull(shadowOf(app as Application).nextStartedActivity)
    }

    /** The browser opens [url]. */
    private fun arrive(url: String) = compose.runOnUiThread {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)
        val activity = Robolectric.buildActivity(SignInCallbackActivity::class.java, intent).create().get()
        assertTrue(activity.isFinishing)
        val next = shadowOf(activity).nextStartedActivity
        assertEquals(MainActivity::class.java.name, next.component?.className)
        assertEquals(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP, next.flags)
    }

    @Test
    fun `a callback nobody asked for, or that comes after the browser was closed, changes nothing`() {
        arrive("${OAuthCallback.URL}?code=$CODE")
        compose.onNodeWithText(SignInCopy.TITLE).assertIsDisplayed()

        tapGoogle()
        compose.onNodeWithContentDescription(OAuthCopy.REDIRECTING).assertIsNotEnabled()
        // The tab covers the app, and the reader closes it.
        scenario.moveToState(Lifecycle.State.CREATED)
        assertEquals(OAuthProvider.GOOGLE, state.oauthProvider)
        scenario.moveToState(Lifecycle.State.RESUMED)
        compose.onNodeWithContentDescription(OAuthCopy.describe(OAuthProvider.GOOGLE)).assertIsDisplayed()
        arrive("${OAuthCallback.URL}?code=late-$CODE")
        assertEquals(SessionState(SessionState.Screen.SIGN_IN), state)
        assertTrue(app.codes.isEmpty())
    }

    @Test
    fun `a tap opens the provider in a private Custom Tab, and its callback signs in`() {
        val tab = tapGoogle()
        assertEquals("https://auth.example.test/google", tab.dataString)
        assertTrue(tab.getBooleanExtra("androidx.browser.customtabs.extra.ENABLE_EPHEMERAL_BROWSING", false))
        scenario.moveToState(Lifecycle.State.CREATED)
        arrive("${OAuthCallback.URL}?code=$CODE")
        scenario.moveToState(Lifecycle.State.RESUMED)
        compose.onNodeWithText(UnlockCopy.TITLE).assertIsDisplayed()
        assertEquals(listOf(CODE), app.codes)
        assertNull(app.session.keyHolder.keys)
    }

    @Test
    fun `the manifest sends the callback address, and only that host, to the callback screen`() {
        fun receiver(url: String) = app.packageManager.resolveActivity(
            Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE).addCategory(Intent.CATEGORY_DEFAULT)
                .setPackage(app.packageName),
            0,
        )?.activityInfo?.name
        assertEquals(SignInCallbackActivity::class.java.name, receiver("${OAuthCallback.URL}?code=$CODE"))
        assertNull(receiver("${OAuthCallback.SCHEME}://other?code=$CODE"))
    }

    @Test
    fun `a phone with no browser is told apart from one that opened a tab`() {
        val noBrowser = object : ContextWrapper(app) {
            override fun startActivity(intent: Intent?, options: android.os.Bundle?) = throw ActivityNotFoundException()
        }
        assertFalse(noBrowser.openSignInTab("https://auth.example.test/google"))
    }
}
