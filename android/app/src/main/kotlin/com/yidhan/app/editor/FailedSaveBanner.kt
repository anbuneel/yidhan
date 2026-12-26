package com.yidhan.app.editor

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.yidhan.app.session.corner
import com.yidhan.app.session.sans
import com.yidhan.app.theme.Theme
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.store.SaveFailure

/** The banner of [open], while a save has failed. It goes above the title: the keyboard fills the bottom. */
@Composable
fun FailedSaveBanner(open: OpenNote, modifier: Modifier = Modifier) {
    val state by open.saver.state.collectAsState()
    val failure = open.failure(state) ?: return
    FailedSaveBanner(failure, open.copyFailed, onRetry = { open.retry() }, onCopy = { open.copy() }, modifier)
}

/** "Not saved", what the reader can do about it, Retry and Copy: the web's save error banner. The words stay on screen under it. */
@Composable
internal fun FailedSaveBanner(failure: SaveFailure, copyFailed: Boolean, onRetry: () -> Unit, onCopy: () -> Unit, modifier: Modifier = Modifier) = FlowRow(
    modifier.fillMaxWidth().clip(corner).background(Theme.colors.bgSecondary).border(1.dp, Theme.colors.error, corner)
        .padding(start = 16.dp, top = 8.dp, end = 8.dp, bottom = 8.dp),
    // The buttons go under the words when large text leaves no room beside them.
    horizontalArrangement = Arrangement.spacedBy(8.dp),
    itemVerticalAlignment = Alignment.CenterVertically,
) {
    Column(Modifier.weight(1f).heightIn(min = 48.dp).semantics { liveRegion = LiveRegionMode.Polite }, verticalArrangement = Arrangement.Center) {
        BasicText(NoteSaveCopy.NOT_SAVED, style = sans(14, 20, Theme.colors.textPrimary))
        for (line in listOfNotNull(NoteSaveCopy.detail(failure), NoteSaveCopy.COPY_FAILED.takeIf { copyFailed })) {
            BasicText(line, style = sans(14, 20, Theme.colors.textSecondary))
        }
    }
    Action(NoteSaveCopy.RETRY, Theme.colors.ctaText, onRetry, Modifier.background(Theme.colors.ctaBg, corner))
    Action(NoteSaveCopy.COPY, Theme.colors.textSecondary, onCopy, Modifier.border(1.dp, Theme.colors.glassBorder, corner))
}

@Composable
private fun Action(title: String, color: Color, onClick: () -> Unit, modifier: Modifier) = Box(
    modifier.clip(corner).clickable(role = Role.Button, onClick = onClick).heightIn(min = 48.dp).padding(horizontal = 14.dp),
    contentAlignment = Alignment.Center,
) {
    BasicText(title, style = sans(14, 18, color, semibold = true))
}
