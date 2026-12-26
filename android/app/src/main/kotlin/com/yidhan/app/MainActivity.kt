package com.yidhan.app

import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.graphics.toArgb
import androidx.core.graphics.drawable.toDrawable
import com.yidhan.app.renderer.LocalReadingScale
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.theme.DarkColors
import com.yidhan.app.theme.LightColors
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.settings.ThemeChoice

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val app = application as YidhanApplication
        app.biometricPrompter.attach(this)
        setContent {
            val theme by app.settings.theme.collectAsState()
            val textSize by app.settings.textSize.collectAsState()
            val isDark = theme?.let { it == ThemeChoice.DARK } ?: isSystemInDarkTheme()
            LaunchedEffect(isDark) { matchWindow(isDark) }
            YidhanTheme(isDark) {
                CompositionLocalProvider(LocalReadingScale provides textSize.scale) {
                    SessionRoot(app.session, app.library, app.tools)
                }
            }
        }
    }

    /** Also runs when the reader closes the sign-in browser. A callback has been handled by then. */
    override fun onResume() {
        super.onResume()
        (application as YidhanApplication).session.returnedToApp()
    }

    /** The bars' icons and the page behind Compose follow the app's theme, which may not be the phone's. */
    private fun matchWindow(isDark: Boolean) {
        fun scrim(page: androidx.compose.ui.graphics.Color) = page.copy(alpha = 0.9f).toArgb()
        enableEdgeToEdge(
            SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT) { isDark },
            SystemBarStyle.auto(scrim(LightColors.bgPrimary), scrim(DarkColors.bgPrimary)) { isDark },
        )
        window.setBackgroundDrawable((if (isDark) DarkColors else LightColors).bgPrimary.toArgb().toDrawable())
    }
}
