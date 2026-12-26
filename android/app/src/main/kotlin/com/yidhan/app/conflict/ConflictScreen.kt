package com.yidhan.app.conflict

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import com.yidhan.app.library.sans
import com.yidhan.app.library.serif
import com.yidhan.app.session.SessionBody
import com.yidhan.app.session.SessionHint
import com.yidhan.app.session.SessionNotice
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.session.SessionSecondaryButton
import com.yidhan.app.session.SessionSheet
import com.yidhan.app.session.SessionTitle
import com.yidhan.app.theme.Theme
import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictCopy
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.conflict.ConflictText
import com.yidhan.core.conflict.ConflictVersion
import com.yidhan.core.library.NotePreview
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

private val card = RoundedCornerShape(12.dp)

/**
 * The two versions of a note in conflict, what differs, and the reader's choice
 * (`ConflictModal.tsx`, `ConflictScreen.swift`). One above the other, as on the iPhone.
 *
 * It reads and writes nothing itself. [onChoose] settles the conflict (`SyncEngine.resolveConflict`)
 * and throws when nothing was written: the screen then says so and stays. The caller closes it, or
 * shows a new [preview] when a version had changed, and everything here starts again.
 *
 * The back button is Not now, and does nothing while a choice is on its way.
 */
@Composable
fun ConflictScreen(preview: ConflictPreview, onChoose: suspend (ConflictChoice) -> Unit, onNotNow: () -> Unit) = key(preview) {
    val scope = rememberCoroutineScope()
    var chosen by remember { mutableStateOf<ConflictChoice?>(null) }
    var hasFailed by remember { mutableStateOf(false) }

    BackHandler { if (chosen == null) onNotNow() }

    @Composable
    fun ChoiceButton(choice: ConflictChoice, modifier: Modifier = Modifier) {
        val button = ConflictCopy.button(choice, preview.isDeletedElsewhere)
        SessionSecondaryButton(
            if (chosen == choice) button.busy else button.label,
            {
                if (chosen == null) {
                    chosen = choice
                    hasFailed = false
                    scope.launch {
                        try {
                            onChoose(choice)
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            hasFailed = true
                            chosen = null
                        }
                    }
                }
            },
            modifier.semantics { contentDescription = button.spoken },
            isEnabled = preview.canChoose && chosen == null,
        )
    }

    SessionSheet {
        SessionTitle(ConflictCopy.TITLE, Modifier.padding(bottom = 8.dp))
        SessionBody(ConflictCopy.body(preview), Modifier.padding(bottom = 24.dp))
        for ((choice, version) in listOf(ConflictChoice.LOCAL to preview.local, ConflictChoice.SERVER to preview.server)) {
            val isLocal = choice == ConflictChoice.LOCAL
            Version(
                if (isLocal) ConflictCopy.THIS_DEVICE else ConflictCopy.OTHER_DEVICE,
                if (isLocal) preview.localEditedAt else preview.serverEditedAt,
                version,
                isChosen = chosen == choice,
                isLeft = chosen != null && chosen != choice && chosen != ConflictChoice.BOTH,
            ) { ChoiceButton(choice, Modifier.padding(top = 16.dp)) }
        }
        val local = preview.local
        val server = preview.server
        if (local is ConflictVersion.Opened && server is ConflictVersion.Opened) Changes(local.text.content, server.text.content)
        if (hasFailed) SessionNotice(ConflictCopy.FAILED, Modifier.padding(bottom = 16.dp))
        ChoiceButton(ConflictChoice.BOTH)
        BasicText(
            ConflictCopy.bothHint(preview.isDeletedElsewhere),
            Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 8.dp),
            style = sans(14, 20, Theme.colors.textSecondary).copy(textAlign = TextAlign.Center),
        )
        SessionQuietButton(ConflictCopy.NOT_NOW, onNotNow, isEnabled = chosen == null)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Version(device: String, editedAt: Long?, version: ConflictVersion, isChosen: Boolean, isLeft: Boolean, button: @Composable () -> Unit) = Column(
    Modifier.padding(bottom = 16.dp).fillMaxWidth().alpha(if (isLeft) 0.5f else 1f).background(Theme.colors.bgSecondary, card)
        .border(if (isChosen) 2.dp else 1.dp, if (isChosen) Theme.colors.accent else Theme.colors.glassBorder, card).padding(16.dp),
) {
    // The date goes under the name when the text is large.
    FlowRow(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.SpaceBetween) {
        SessionHint(device)
        if (editedAt != null) SessionHint(remember(editedAt) { dateAndTime(editedAt) })
    }
    val (title, body) = when (version) {
        is ConflictVersion.Opened -> remember(version) { NotePreview.of(version.text).run { title to text } }
        ConflictVersion.Locked -> ConflictCopy.LOCKED_TITLE to ConflictCopy.LOCKED_BODY
        ConflictVersion.Deleted -> ConflictCopy.DELETED_TITLE to ConflictCopy.DELETED_BODY
    }
    BasicText(title, style = serif(20, 26, Theme.colors.textPrimary, semibold = true), maxLines = 2, overflow = TextOverflow.Ellipsis)
    if (version is ConflictVersion.Opened) {
        if (body.isNotEmpty()) {
            BasicText(body, Modifier.padding(top = 4.dp), style = serif(16, 24, Theme.colors.textSecondary), maxLines = 4, overflow = TextOverflow.Ellipsis)
        }
        SessionHint(remember(version) { ConflictCopy.words(ConflictText.wordCount(version.text.content)) }, Modifier.padding(top = 8.dp))
    } else {
        SessionHint(body, Modifier.padding(top = 4.dp))
    }
    button()
}

private fun dateAndTime(millis: Long): String =
    DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).format(Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()))

@Composable
private fun Changes(local: String, server: String) = Column(Modifier.padding(top = 8.dp, bottom = 24.dp)) {
    val changes = remember(local, server) { ConflictText.changes(local, server) }
    BasicText(ConflictCopy.CHANGES, Modifier.semantics { heading() }, style = sans(14, 20, Theme.colors.textPrimary, semibold = true))
    for (line in changes.onlyServer) Change(ConflictCopy.OTHER_DEVICE, line, TextDecoration.LineThrough)
    for (line in changes.onlyLocal) Change(ConflictCopy.THIS_DEVICE, line, TextDecoration.Underline)
    if (changes.onlyServer.isEmpty() && changes.onlyLocal.isEmpty()) SessionHint(ConflictCopy.WORDS_MATCH, Modifier.padding(top = 8.dp), Theme.colors.textPrimary)
    SessionHint(ConflictCopy.OTHER_KEPT, Modifier.padding(top = 12.dp))
}

@Composable
private fun Change(device: String, line: String, decoration: TextDecoration) = BasicText(
    buildAnnotatedString {
        withStyle(sans(14, 24, Theme.colors.textSecondary).toSpanStyle()) { append("$device: ") }
        withStyle(SpanStyle(textDecoration = decoration)) { append(line) }
    },
    Modifier.padding(top = 8.dp),
    style = serif(16, 24, Theme.colors.textPrimary),
)
