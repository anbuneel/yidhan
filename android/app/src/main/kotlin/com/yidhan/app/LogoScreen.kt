package com.yidhan.app

import android.content.res.Configuration
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import com.yidhan.app.theme.Theme
import com.yidhan.app.theme.YidhanTheme

/** The first screen: the leaf mark on the theme page colour, in light and dark. */
@Composable
fun LogoScreen() {
    Box(
        modifier = Modifier.fillMaxSize().background(Theme.colors.bgPrimary),
        contentAlignment = Alignment.Center,
    ) {
        LogoMark(Modifier.size(120.dp))
    }
}

/**
 * The full leaf drawing from src/components/logoPaths.ts (FULL_MARK). The sun is marigold;
 * the leaf takes the accent, as --color-brand-leaf does on the web. Both drawings share one
 * view box, so they overlay.
 */
@Composable
fun LogoMark(modifier: Modifier = Modifier) {
    Box(modifier) {
        Image(
            painter = painterResource(R.drawable.logo_sun),
            contentDescription = null,
            modifier = Modifier.matchParentSize(),
            colorFilter = ColorFilter.tint(Theme.colors.brandMarigold),
        )
        Image(
            painter = painterResource(R.drawable.logo_leaf),
            contentDescription = stringResource(R.string.app_name),
            modifier = Modifier.matchParentSize(),
            colorFilter = ColorFilter.tint(Theme.colors.accent),
        )
    }
}

@Preview(name = "Light")
@Preview(name = "Dark", uiMode = Configuration.UI_MODE_NIGHT_YES)
@Composable
private fun LogoScreenPreview() {
    YidhanTheme { LogoScreen() }
}
