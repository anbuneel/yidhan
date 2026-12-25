package com.yidhan.app.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.staticCompositionLocalOf

private val LocalThemeColors = staticCompositionLocalOf<ThemeColors> {
    error("Wrap the screen in YidhanTheme")
}

/** The colours of the current theme, for example `Theme.colors.bgPrimary`. */
object Theme {
    val colors: ThemeColors
        @Composable @ReadOnlyComposable
        get() = LocalThemeColors.current
}

/** Gives [content] the Light or Dark theme from Theme.generated.kt. Follows the system. */
@Composable
fun YidhanTheme(dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalThemeColors provides if (dark) DarkColors else LightColors, content = content)
}
