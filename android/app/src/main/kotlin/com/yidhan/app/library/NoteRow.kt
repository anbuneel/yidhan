package com.yidhan.app.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.theme.Theme
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.search.SearchMatch
import java.time.Instant

/**
 * One note as a row (`NoteRow` in `LibraryScreen.swift`): the title and date, one line of
 * preview, one tag. A hairline under each, no sheet. A locked note has nothing to open. A search
 * result has its [match] marked, as on a card.
 */
@Composable
internal fun NoteRow(note: LibraryNote, now: Instant, isLast: Boolean, onOpen: () -> Unit, onRetry: () -> Unit, match: SearchMatch? = null) = Column {
    val opened = note.opened
    if (opened == null) LockedNote(note, now, onRetry, Modifier.padding(vertical = 14.dp)) else OpenRow(note, opened, now, match, onOpen)
    if (!isLast) Box(Modifier.fillMaxWidth().height(1.dp).background(Theme.colors.glassBorder))
}

@Composable
private fun OpenRow(note: LibraryNote, opened: LibraryNote.Opened, now: Instant, match: SearchMatch?, onOpen: () -> Unit) {
    val colors = Theme.colors
    val (title, text) = searched(opened.preview, match)
    // At the largest text sizes the date goes under the title, so neither is squeezed.
    val isLarge = LocalDensity.current.fontScale >= 1.5f
    val date: @Composable () -> Unit = {
        note.editedAt?.let { BasicText(LibraryTime.relative(it, now), style = sans(13, 18, colors.textSecondary), maxLines = 1) }
    }
    Column(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onOpen).heightIn(min = 48.dp).padding(vertical = 12.dp)) {
        Row {
            if (note.pinned) Icon(R.drawable.ic_bookmark, LibraryCopy.PINNED, colors.brandMarigold, Modifier.padding(top = 4.dp, end = 8.dp).size(16.dp))
            BasicText(
                title, Modifier.weight(1f).alignByBaseline(), style = serif(18, 24, colors.textPrimary),
                maxLines = if (isLarge) 4 else 2, overflow = TextOverflow.Ellipsis,
            )
            if (!isLarge) Box(Modifier.padding(start = 12.dp).alignByBaseline()) { date() }
        }
        if (isLarge) date()
        // One line of the same length, so the marks stay where they are.
        val line = AnnotatedString(text.text.replace('\n', ' '), text.spanStyles)
        if (line.isNotEmpty()) {
            BasicText(line, Modifier.padding(top = 4.dp), style = serif(15, 22, colors.textSecondary), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (note.tags.isNotEmpty()) {
            BasicText(
                LibraryCopy.tagLine(note.tags, shown = 1), Modifier.padding(top = 4.dp), style = sans(13, 18, colors.textSecondary),
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
