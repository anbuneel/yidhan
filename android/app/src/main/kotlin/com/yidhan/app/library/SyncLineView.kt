package com.yidhan.app.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.theme.Theme
import com.yidhan.core.sync.SyncLine

/** [line] with its icon and, for blocked changes, the retry (`SyncIndicator.tsx`, `SyncStatusLineView.swift`). Nothing when it is hidden. */
@Composable
internal fun SyncLineView(line: SyncLine, onRetry: () -> Unit) {
    val text = line.text ?: return
    val (icon, color) = when (line) {
        is SyncLine.Blocked -> R.drawable.ic_blocked to Theme.colors.destructive
        SyncLine.Offline -> R.drawable.ic_offline to Theme.colors.textSecondary
        else -> R.drawable.ic_pending to Theme.colors.textSecondary
    }
    Row(Modifier.fillMaxWidth().background(Theme.colors.bgTertiary).padding(horizontal = 16.dp, vertical = 10.dp)) {
        Icon(icon, null, color, Modifier.padding(top = 1.dp).size(18.dp))
        Column(Modifier.weight(1f).padding(start = 10.dp)) {
            BasicText(
                text,
                Modifier.semantics {
                    contentDescription = line.spoken.orEmpty()
                    liveRegion = LiveRegionMode.Polite
                },
                style = sans(14, 20, Theme.colors.textSecondary),
            )
            when ((line as? SyncLine.Blocked)?.retry) {
                // The words of the button line up with those above.
                SyncLine.Retry.AVAILABLE -> TextButton(SyncLine.RETRY, onRetry, Modifier.offset(x = (-12).dp))
                SyncLine.Retry.RUNNING -> Caption(SyncLine.RETRYING)
                SyncLine.Retry.OFFLINE -> Caption(SyncLine.RECONNECT)
                SyncLine.Retry.DATABASE_BEHIND -> Caption(SyncLine.WAITS_FOR_DATABASE)
                null -> Unit
            }
        }
    }
}

@Composable
private fun Caption(text: String) = BasicText(text, Modifier.padding(top = 4.dp), style = sans(13, 18, Theme.colors.textSecondary))
