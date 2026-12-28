package com.yidhan.app.letters

import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.yidhan.app.renderer.CheckboxDrawing
import com.yidhan.app.session.CopyButton
import com.yidhan.app.session.SessionBody
import com.yidhan.app.session.SessionCard
import com.yidhan.app.session.SessionHint
import com.yidhan.app.session.SessionNotice
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.session.SessionSecondaryButton
import com.yidhan.app.session.corner
import com.yidhan.app.session.sans
import com.yidhan.app.session.shareSecret
import com.yidhan.app.settings.ChoiceRow
import com.yidhan.app.theme.Theme
import com.yidhan.core.letters.LetterCopy
import com.yidhan.core.letters.LetterExpiry
import com.yidhan.core.letters.LetterSheet
import com.yidhan.core.letters.LetterSheet.Phase
import com.yidhan.core.letters.LetterState

/**
 * "Share as letter" over the open note (`LetterSheet.swift`). [onClose] closes [sheet] too, which drops
 * the link: when the reader is done, and when the note goes from the screen. A turn of the phone keeps it.
 *
 * The dialog's window takes `FLAG_SECURE` from the activity's, so the link is in no screenshot and not in
 * the recent apps.
 */
@Composable
internal fun LetterDialog(sheet: LetterSheet, onClose: () -> Unit) {
    val state by sheet.state.collectAsState()
    val activity = LocalActivity.current
    DisposableEffect(sheet) { onDispose { if (activity?.isChangingConfigurations != true) onClose() } }
    // As the web's dialog, it does not close while it writes.
    Dialog({ if (!sheet.state.value.phase.isWriting) onClose() }) { LetterCard(state, remember(sheet) { LetterActions(sheet) }, onClose) }
}

/** What the card asks of its [LetterSheet]. By default nothing, for the debug gallery. */
internal class LetterActions(
    val load: () -> Unit = {},
    val create: () -> Unit = {},
    val stop: () -> Unit = {},
    val setExpiry: (LetterExpiry) -> Unit = {},
    val changeExpiry: (LetterExpiry) -> Unit = {},
    val setIncludesTitle: (Boolean) -> Unit = {},
) {
    constructor(sheet: LetterSheet) :
        this({ sheet.load() }, { sheet.create() }, { sheet.stop() }, sheet::setExpiry, { sheet.changeExpiry(it) }, sheet::setIncludesTitle)
}

/** Every state of the sheet. What it cannot do now is off, or not there. */
@Composable
internal fun LetterCard(state: LetterSheet.State, actions: LetterActions, onClose: () -> Unit) = SessionCard(LetterCopy.TITLE, LetterCopy.INTRO) {
    val (letter, link) = state.letter to state.link
    // Over the link, so it is seen without a scroll.
    state.notice?.let { notice ->
        BasicText(
            LetterCopy.notice(notice),
            Modifier.padding(bottom = 16.dp).semantics { liveRegion = LiveRegionMode.Polite },
            style = sans(14, 20, Theme.colors.success),
        )
    }
    when {
        state.phase == Phase.LOADING -> SessionHint(LetterCopy.LOADING)
        state.phase == Phase.REFUSED -> Refusal(state)
        state.phase == Phase.NOT_LOADED -> SessionSecondaryButton(LetterCopy.TRY_AGAIN, actions.load)
        state.phase == Phase.CLOSED -> Unit
        link != null && letter is LetterState.Live -> MadeLink(link, letter, state, actions)
        letter is LetterState.Live -> SharedBefore(letter, state, actions)
        else -> NewLetterForm(letter, state, actions)
    }
    state.problem?.let { SessionNotice(LetterCopy.problem(it), Modifier.padding(top = 12.dp)) }
    SessionQuietButton(LetterCopy.DONE, onClose, Modifier.padding(top = 8.dp), isEnabled = !state.phase.isWriting)
}

@Composable
private fun Refusal(state: LetterSheet.State) = state.refusal?.let {
    SessionBody(LetterCopy.refusal(it), Modifier.semantics { liveRegion = LiveRegionMode.Polite }, isStrong = true)
}

/** No letter is out. */
@Composable
private fun NewLetterForm(letter: LetterState, state: LetterSheet.State, actions: LetterActions) = Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
    val isReady = state.phase == Phase.READY
    LetterCopy.past(letter)?.let { SessionHint(it) }
    if (state.refusal != null) {
        Refusal(state)
        return@Column
    }
    ChoiceRow(LetterCopy.EXPIRES_IN, LetterExpiry.entries, state.expiry, actions.setExpiry, isEnabled = isReady)
    Row(
        Modifier.fillMaxWidth().toggleable(state.includesTitle, isReady, Role.Checkbox, onValueChange = actions.setIncludesTitle).heightIn(min = 48.dp),
        Arrangement.spacedBy(12.dp),
        Alignment.CenterVertically,
    ) {
        CheckboxDrawing(state.includesTitle, Modifier.size(20.dp))
        BasicText(LetterCopy.INCLUDE_TITLE, style = sans(16, 22, Theme.colors.textPrimary))
    }
    SessionHint(LetterCopy.KEY_WARNING)
    CreateButton(LetterCopy.CREATE, state, actions)
}

@Composable
private fun CreateButton(title: String, state: LetterSheet.State, actions: LetterActions) {
    val isCreating = state.phase == Phase.CREATING
    SessionPrimaryButton(if (isCreating) LetterCopy.CREATING else title, actions.create, isEnabled = state.phase == Phase.READY, isBusy = isCreating)
}

/** A letter is out, and this phone cannot show its link. */
@Composable
private fun SharedBefore(letter: LetterState.Live, state: LetterSheet.State, actions: LetterActions) = Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
    SessionBody(LetterCopy.ALREADY_SHARED, isStrong = true)
    SessionBody(LetterCopy.ALREADY_SHARED_HOW)
    Expiry(letter, state, actions)
    if (state.refusal != null) Refusal(state) else CreateButton(LetterCopy.MAKE_NEW, state, actions)
    StopButton(state, actions)
}

/** The link, just made. */
@Composable
private fun MadeLink(link: String, letter: LetterState.Live, state: LetterSheet.State, actions: LetterActions) = Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
    val context = LocalContext.current
    // It cannot be selected: the system's own Copy would not mark it as a secret.
    BasicText(
        link,
        Modifier.fillMaxWidth().border(1.dp, Theme.colors.inputBorder, corner).padding(12.dp).semantics { contentDescription = LetterCopy.LINK_LABEL },
        style = sans(14, 20, Theme.colors.textPrimary).copy(fontFamily = FontFamily.Monospace),
    )
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        CopyButton(link, Modifier.weight(1f), isMain = true)
        SessionSecondaryButton(LetterCopy.SHARE, { context.shareSecret(link) }, Modifier.weight(1f))
    }
    SessionHint(LetterCopy.PRIVACY)
    Expiry(letter, state, actions)
    StopButton(state, actions)
}

/** The end of the letter that is out. A tap on the chosen one is a change too: the days start again. */
@Composable
private fun Expiry(letter: LetterState.Live, state: LetterSheet.State, actions: LetterActions) = Column {
    ChoiceRow(
        LetterCopy.LIVE_EXPIRES_IN, LetterExpiry.entries, state.expiry, actions.changeExpiry, LetterCopy.expires(letter.ends),
        isEnabled = state.phase == Phase.READY && !state.isUnsettled && state.refusal != com.yidhan.core.letters.LetterRefusal.CLIENT_OUTDATED,
    )
}

@Composable
private fun StopButton(state: LetterSheet.State, actions: LetterActions) =
    SessionSecondaryButton(if (state.phase == Phase.STOPPING) LetterCopy.STOPPING else LetterCopy.STOP, actions.stop, isEnabled = state.phase == Phase.READY)
