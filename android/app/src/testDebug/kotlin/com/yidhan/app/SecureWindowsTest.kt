package com.yidhan.app

import android.app.Activity
import android.view.View
import android.view.WindowManager
import android.view.inspector.WindowInspector
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.text.BasicText
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.window.Dialog
import androidx.test.core.app.ActivityScenario
import com.yidhan.app.gallery.GalleryActivity
import com.yidhan.app.library.LibraryScreen
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryState
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The app switcher and screenshots show nothing: every window the app opens has `FLAG_SECURE`. */
@RunWith(RobolectricTestRunner::class)
class SecureWindowsTest {
    @get:Rule
    val compose = createEmptyComposeRule()

    private fun isSecure(flags: Int) = flags and WindowManager.LayoutParams.FLAG_SECURE != 0

    @Test
    @Config(sdk = [28, 35])
    fun `every activity is secure, after a turn of the phone too`() {
        for (activity in listOf<Class<out Activity>>(MainActivity::class.java, GalleryActivity::class.java)) {
            ActivityScenario.launch(activity).use { scenario ->
                scenario.onActivity { assertTrue(isSecure(it.window.attributes.flags), activity.simpleName) }
                scenario.recreate()
                scenario.onActivity { assertTrue(isSecure(it.window.attributes.flags), activity.simpleName) }
            }
        }
    }

    @Test
    @Config(sdk = [35])
    fun `the library's menu and a dialog are windows of their own, and secure`() {
        ActivityScenario.launch(ComponentActivity::class.java).use { scenario ->
            scenario.onActivity {
                it.setContent {
                    YidhanTheme(false) {
                        LibraryScreen(LibraryState.Loading, Instant.EPOCH, {}, {}, {}, {}, {}, {})
                        Dialog(onDismissRequest = {}) { BasicText("A dialog") }
                    }
                }
            }
            compose.onNodeWithText("A dialog").assertExists()
            compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
            compose.onNodeWithText(LibraryCopy.LOCK_NOW).assertExists()
            val windows = WindowInspector.getGlobalWindowViews().map(View::getLayoutParams).filterIsInstance<WindowManager.LayoutParams>()
            assertEquals(3, windows.size)
            assertTrue(windows.all { isSecure(it.flags) }, windows.joinToString { "${it.title} ${isSecure(it.flags)}" })
        }
    }
}
