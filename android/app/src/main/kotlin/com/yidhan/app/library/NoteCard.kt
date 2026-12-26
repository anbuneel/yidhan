package com.yidhan.app.library

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.AbsoluteRoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.dropShadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.theme.DarkColors
import com.yidhan.app.theme.Theme
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.search.SearchMatch
import java.time.Instant

/** The leaf corner, `--radius-card: 2px 24px 4px 24px`. Note cards only (`DESIGN.md`). */
private val leaf = AbsoluteRoundedCornerShape(topLeft = 2.dp, topRight = 24.dp, bottomRight = 4.dp, bottomLeft = 24.dp)

/**
 * One note as a card (`NoteCard.tsx`): the title, up to five lines of preview, two tags and the
 * date. A locked note is a card with nothing to open. A search result has its [match] marked, and
 * the text around it for a preview.
 */
@Composable
internal fun NoteCard(note: LibraryNote, now: Instant, onOpen: () -> Unit, onRetry: () -> Unit, match: SearchMatch? = null, onMenu: (() -> Unit)? = null) {
    val opened = note.opened
    if (opened == null) LockedCard(note, now, onRetry) else OpenCard(note, opened, now, match, onOpen, onMenu)
}

@Composable
private fun OpenCard(note: LibraryNote, opened: LibraryNote.Opened, now: Instant, match: SearchMatch?, onOpen: () -> Unit, onMenu: (() -> Unit)?) =
    CardSheet(Modifier.opens(onOpen, onMenu)) {
        val colors = Theme.colors
        val (title, text) = searched(opened.preview, match)
        Row(Modifier.padding(bottom = if (text.isEmpty()) 14.dp else 10.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            BasicText(title, Modifier.weight(1f), style = serif(20, 26, colors.textPrimary, semibold = true), maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (note.pinned) Icon(R.drawable.ic_bookmark, LibraryCopy.PINNED, colors.brandMarigold, Modifier.padding(top = 5.dp).size(16.dp))
        }
        if (text.isNotEmpty()) {
            BasicText(text, Modifier.padding(bottom = 16.dp), style = serif(15, 23, colors.textSecondary), maxLines = 5, overflow = TextOverflow.Ellipsis)
        }
        // Wraps, so with large text the date goes under the tags.
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            BasicText(LibraryCopy.tagLine(note.tags), Modifier.padding(end = 12.dp), style = sans(13, 18, colors.textSecondary), maxLines = 1, overflow = TextOverflow.Ellipsis)
            note.editedAt?.let { BasicText(LibraryTime.relative(it, now), style = sans(13, 18, colors.textSecondary), maxLines = 1) }
        }
    }

/** A note whose ciphertext did not open (`LockedNoteCard.tsx`). */
@Composable
private fun LockedCard(note: LibraryNote, now: Instant, onRetry: () -> Unit) = CardSheet { LockedNote(note, now, onRetry) }

/** What a locked note says, as a card and as a row. */
@Composable
internal fun LockedNote(note: LibraryNote, now: Instant, onRetry: () -> Unit, modifier: Modifier = Modifier) {
    val colors = Theme.colors
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(R.drawable.ic_lock, null, colors.textTertiary, Modifier.padding(top = 2.dp).size(20.dp))
        Column {
            BasicText(LibraryCopy.LOCKED_TITLE, style = serif(18, 24, colors.textPrimary))
            BasicText(LibraryCopy.LOCKED_BODY, Modifier.padding(top = 6.dp), style = sans(15, 22, colors.textSecondary))
            Row(
                Modifier.clickable(role = Role.Button, onClick = onRetry).heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                BasicText(LibraryCopy.RETRY, style = sans(15, 22, colors.accentText).copy(textDecoration = TextDecoration.Underline))
            }
            note.editedAt?.let { BasicText(LibraryCopy.lockedSaved(LibraryTime.relative(it, now)), style = sans(13, 18, colors.textSecondary)) }
        }
    }
}

/** The card colour, a faint green at the foot, a hairline, and in light a slight lift. */
@Composable
private fun CardSheet(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    val colors = Theme.colors
    val lift = if (colors === DarkColors) {
        Modifier
    } else {
        // `--shadow-md`.
        Modifier.dropShadow(leaf, Shadow(16.dp, colors.textPrimary, offset = DpOffset(0.dp, 6.dp), alpha = 0.07f))
    }
    Column(
        Modifier.fillMaxWidth().then(lift).clip(leaf).background(colors.cardBg)
            .background(Brush.verticalGradient(listOf(colors.accent.copy(alpha = 0f), colors.accent.copy(alpha = 0.03f))))
            .border(1.dp, colors.glassBorder, leaf)
            .then(modifier)
            .padding(start = 24.dp, top = 22.dp, end = 24.dp, bottom = 20.dp),
        content = content,
    )
}
