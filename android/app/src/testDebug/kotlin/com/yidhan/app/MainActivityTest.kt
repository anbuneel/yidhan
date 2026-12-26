package com.yidhan.app

import android.graphics.drawable.ColorDrawable
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.core.view.WindowInsetsControllerCompat
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.theme.DarkColors
import com.yidhan.app.theme.LightColors
import com.yidhan.core.settings.ThemeChoice
import kotlin.test.Test
import kotlin.test.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class MainActivityTest {
    @get:Rule
    val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun `a build with no Supabase project starts, says so and survives a rotation`() {
        assumeTrue(BuildConfig.SUPABASE_HOST.isEmpty())
        compose.onNodeWithText("Not configured").assertIsDisplayed()
        compose.activityRule.scenario.recreate()
        compose.onNodeWithText("Not configured").assertIsDisplayed()
    }

    @Test
    fun `a chosen theme colours the window and its bars, whatever the phone's is`() {
        val settings = (ApplicationProvider.getApplicationContext<YidhanApplication>()).settings
        for ((choice, colors) in listOf(ThemeChoice.DARK to DarkColors, ThemeChoice.LIGHT to LightColors)) {
            compose.runOnUiThread { settings.setTheme(choice) }
            compose.waitForIdle()
            val window = compose.activity.window
            assertEquals(colors.bgPrimary.toArgb(), (window.decorView.background as ColorDrawable).color, choice.label)
            assertEquals(choice == ThemeChoice.LIGHT, WindowInsetsControllerCompat(window, window.decorView).isAppearanceLightStatusBars, choice.label)
        }
    }
}
