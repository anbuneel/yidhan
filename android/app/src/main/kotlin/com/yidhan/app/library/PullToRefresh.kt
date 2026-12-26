package com.yidhan.app.library

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp

/** How far the finger drags a list that is already at its top before letting go refreshes it. */
private val PULL = 96.dp

/**
 * Calls [onRefresh] when the reader drags the scrolling [content] down past its top and lets
 * go. The content follows at half the finger's speed. The library's menu has the same action,
 * for a reader who cannot drag.
 */
@Composable
internal fun PullToRefresh(onRefresh: () -> Unit, content: @Composable () -> Unit) {
    val refresh by rememberUpdatedState(onRefresh)
    val enough = with(LocalDensity.current) { PULL.toPx() }
    var pulled by remember { mutableFloatStateOf(0f) }
    val connection = remember(enough) {
        object : NestedScrollConnection {
            /** Dragging back up closes the gap before the list scrolls. */
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (pulled == 0f || available.y >= 0) return Offset.Zero
                val used = maxOf(available.y, -pulled)
                pulled += used
                return Offset(0f, used)
            }

            /** What the list could not use, and only from a finger: a fling to the top does not refresh. */
            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput || available.y <= 0) return Offset.Zero
                pulled += available.y
                return Offset(0f, available.y)
            }

            /** The finger is up. */
            override suspend fun onPreFling(available: Velocity): Velocity {
                if (pulled == 0f) return Velocity.Zero
                val far = pulled >= enough
                pulled = 0f
                if (far) refresh()
                return available
            }
        }
    }
    Box(Modifier.fillMaxSize().nestedScroll(connection).graphicsLayer { translationY = minOf(pulled, enough * 1.5f) / 2 }) { content() }
}
