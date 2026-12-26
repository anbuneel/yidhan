package com.yidhan.app.library

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalAccessibilityManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.theme.Theme
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.NoteActionCopy
import com.yidhan.core.library.TagCopy
import kotlinx.coroutines.delay

/** What the library offers an account that may edit, besides opening notes. */
class LibraryActions(
    val onPin: (LibraryNote) -> Unit,
    val onDelete: (LibraryNote) -> Unit,
    val onNewTag: () -> Unit,
    val onEditTag: (LibraryTag) -> Unit,
    val onFaded: () -> Unit,
)

/** The items of a note's menu, with delete last. [onTags] is null on the list, as on the iPhone. */
internal fun noteMenu(isPinned: Boolean, onPin: () -> Unit, onDelete: () -> Unit, onTags: (() -> Unit)? = null) = listOfNotNull(
    MenuItem(if (isPinned) NoteActionCopy.UNPIN else NoteActionCopy.PIN, action = onPin),
    onTags?.let { MenuItem(TagCopy.TAGS, action = it) },
    MenuItem(NoteActionCopy.DELETE, isDestructive = true, action = onDelete),
)

/** The open [note]'s menu. */
@Composable
internal fun NoteMenu(note: LibraryNote, actions: NoteActions, onTags: () -> Unit) = MenuButton(
    R.drawable.ic_more,
    NoteActionCopy.MENU,
    noteMenu(note.pinned, { actions.setPinned(note.id, !note.pinned) }, { actions.moveToTrash(note.id) }, onTags),
)

/** The line after an action, with Undo after a trash. It goes by itself, later for a reader who asked Android for more time. */
@Composable
internal fun ActionNotice(actions: NoteActions) {
    val notice = actions.notice ?: return
    val undo = notice.undo
    val time = LocalAccessibilityManager.current
    LaunchedEffect(notice) {
        val shown = if (undo == null) 4_000L else 6_000L
        delay(time?.calculateRecommendedTimeoutMillis(shown, containsIcons = false, containsText = true, containsControls = undo != null) ?: shown)
        actions.dismiss(notice)
    }
    val shape = RoundedCornerShape(12.dp)
    Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), contentAlignment = Alignment.Center) {
        Row(
            Modifier.widthIn(max = 440.dp).clip(shape).background(Theme.colors.bgSecondary).border(1.dp, Theme.colors.glassBorder, shape)
                .heightIn(min = 48.dp).padding(start = 16.dp, end = if (undo == null) 16.dp else 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            BasicText(
                notice.text, Modifier.weight(1f, fill = false).padding(vertical = 12.dp).semantics { liveRegion = LiveRegionMode.Polite },
                style = sans(14, 20, Theme.colors.textPrimary),
            )
            if (undo != null) TextButton(NoteActionCopy.UNDO, { actions.undoTrash(undo) })
        }
    }
}
