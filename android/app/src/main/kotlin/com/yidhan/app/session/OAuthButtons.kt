package com.yidhan.app.session

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.theme.Theme
import com.yidhan.core.session.OAuthCopy
import com.yidhan.core.session.OAuthProvider

/** Google and GitHub side by side, in the web's order. At large text sizes they stack. */
@Composable
internal fun OAuthButtons(working: OAuthProvider?, isEnabled: Boolean, onClick: (OAuthProvider) -> Unit, modifier: Modifier = Modifier) {
    val gap = Arrangement.spacedBy(12.dp)
    if (LocalDensity.current.fontScale >= 1.3f) {
        Column(modifier, verticalArrangement = gap) {
            for (provider in OAuthProvider.entries) OAuthButton(provider, working == provider, isEnabled, { onClick(provider) })
        }
    } else {
        Row(modifier, horizontalArrangement = gap) {
            for (provider in OAuthProvider.entries) OAuthButton(provider, working == provider, isEnabled, { onClick(provider) }, Modifier.weight(1f))
        }
    }
}

/** A hairline border, the provider's mark and its name, or "Redirecting..." while its browser sign-in runs. */
@Composable
private fun OAuthButton(provider: OAuthProvider, isWorking: Boolean, isEnabled: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) = Row(
    modifier.fillMaxWidth().clip(corner).background(Theme.colors.bgPrimary, corner).border(1.dp, Theme.colors.glassBorder, corner)
        .clickable(enabled = isEnabled, role = Role.Button, onClick = onClick)
        .semantics { contentDescription = if (isWorking) OAuthCopy.REDIRECTING else OAuthCopy.describe(provider) }
        .heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 11.dp),
    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
    verticalAlignment = Alignment.CenterVertically,
) {
    if (!isWorking) {
        // Text is never faded: off is the tertiary colour, and the mark dims instead.
        val mark = Modifier.size(20.dp).alpha(if (isEnabled) 1f else 0.4f)
        when (provider) {
            // Google's own colours, as the web draws it.
            OAuthProvider.GOOGLE -> Image(painterResource(R.drawable.google_mark), null, mark)
            OAuthProvider.GITHUB ->
                Image(painterResource(R.drawable.github_mark), null, mark, colorFilter = ColorFilter.tint(Theme.colors.textPrimary))
        }
    }
    val color = if (isEnabled) Theme.colors.textPrimary else Theme.colors.textTertiary
    BasicText(if (isWorking) OAuthCopy.REDIRECTING else provider.label, style = sans(17, 22, color, semibold = true, align = TextAlign.Center))
}

/** The line between the providers and the email form. */
@Composable
internal fun OrContinueWithEmail(modifier: Modifier = Modifier) = Row(
    modifier,
    horizontalArrangement = Arrangement.spacedBy(16.dp),
    verticalAlignment = Alignment.CenterVertically,
) {
    val line = Modifier.weight(1f).height(1.dp).background(Theme.colors.glassBorder)
    Box(line)
    BasicText(OAuthCopy.DIVIDER, style = sans(14, 18, Theme.colors.textSecondary, align = TextAlign.Center))
    Box(line)
}
