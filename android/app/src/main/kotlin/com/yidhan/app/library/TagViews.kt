package com.yidhan.app.library

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.yidhan.app.R
import com.yidhan.app.session.SessionCard
import com.yidhan.app.session.SessionField
import com.yidhan.app.session.SessionNotice
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.theme.Theme
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.TagCopy
import kotlinx.coroutines.flow.drop

// Tags are words, not chips (`DESIGN.md`, Tags): no fill, border or colour, but for a chosen filter.

/**
 * The filter: "All notes", then each tag (`TagFilterBar` in `NoteActionViews.swift`). A long press
 * edits a tag. [onNew] and [onEdit] are null for an account that may not edit.
 */
@Composable
internal fun TagFilterRow(
    tags: List<LibraryTag>,
    filter: List<LibraryTag>,
    onAll: () -> Unit,
    onTag: (LibraryTag) -> Unit,
    onNew: (() -> Unit)?,
    onEdit: ((LibraryTag) -> Unit)?,
) = Row(Modifier.fillMaxWidth().background(Theme.colors.bgPrimary).horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp)) {
    FilterWord(TagCopy.ALL_NOTES, isChosen = filter.isEmpty(), onAll)
    for (tag in tags) FilterWord(tag.name, isChosen = tag in filter, { onTag(tag) }, onEdit?.let { { it(tag) } })
    if (onNew != null) FilterWord(TagCopy.FILTER_ADD, isChosen = null, onNew, spoken = TagCopy.NEW)
}

@Composable
private fun FilterWord(text: String, isChosen: Boolean?, onClick: () -> Unit, onEdit: (() -> Unit)? = null, spoken: String = text) = Box(
    Modifier
        .combinedClickable(role = Role.Button, onLongClickLabel = onEdit?.let { TagCopy.EDIT }, onLongClick = onEdit, onClick = onClick)
        .semantics {
            if (isChosen != null) selected = isChosen
            if (spoken != text) contentDescription = spoken
        }
        .heightIn(min = 48.dp).padding(horizontal = 8.dp),
    contentAlignment = Alignment.Center,
) {
    val style = sans(15, 20, if (isChosen == true) Theme.colors.accentText else Theme.colors.textSecondary)
    BasicText(text, style = if (isChosen == true) style.copy(textDecoration = TextDecoration.Underline) else style, maxLines = 1)
}

/**
 * The open note's tags, over its words. A tap changes them. With [canTag] false there is only its empty
 * space: the words under it then stay where they are when the line comes.
 */
@Composable
internal fun NoteTagLine(tags: List<LibraryTag>, canTag: Boolean = true, onClick: () -> Unit) {
    val line = TagCopy.line(tags)
    val use = if (canTag) {
        Modifier.clickable(role = Role.Button, onClick = onClick).semantics { if (tags.isNotEmpty()) contentDescription = "${TagCopy.TAGS}: $line" }
    } else {
        Modifier.alpha(0f).clearAndSetSemantics {}
    }
    Box(
        Modifier.fillMaxWidth().then(use)
            .heightIn(min = 48.dp).padding(horizontal = 20.dp),
        contentAlignment = Alignment.CenterStart,
    ) { BasicText(line.ifEmpty { TagCopy.ADD }, style = sans(14, 20, Theme.colors.textSecondary), maxLines = 1, overflow = TextOverflow.Ellipsis) }
}

/** Which of [tags] the [note] has. Each tap is stored at once. */
@Composable
internal fun TagPicker(note: LibraryNote, tags: List<LibraryTag>, actions: NoteActions, onDone: () -> Unit) {
    var isCreating by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    if (isCreating) return TagEditor(tag = null, note.id, actions) { isCreating = false }
    Dialog(onDone) {
        SessionCard(TagCopy.TAGS, body = null) {
            if (tags.isEmpty()) BasicText(TagCopy.NONE, Modifier.padding(bottom = 8.dp), style = sans(15, 22, Theme.colors.textSecondary))
            for (tag in tags) {
                val isOn = note.tags.any { it.id == tag.id }
                Row(
                    Modifier.fillMaxWidth().toggleable(isOn, role = Role.Checkbox) { on -> problem = LowercaseUuid.parse(tag.id)?.let { actions.setTag(it, note.id, on) } }
                        .heightIn(min = 48.dp),
                    Arrangement.spacedBy(12.dp),
                    Alignment.CenterVertically,
                ) {
                    BasicText(tag.name, Modifier.weight(1f), style = sans(16, 22, Theme.colors.textPrimary))
                    if (isOn) Icon(R.drawable.ic_check, null, Theme.colors.accent, Modifier.size(20.dp))
                }
            }
            Box(Modifier.fillMaxWidth().clickable(role = Role.Button) { isCreating = true }.heightIn(min = 48.dp), contentAlignment = Alignment.CenterStart) {
                BasicText(TagCopy.CREATE_NEW, style = sans(16, 22, Theme.colors.accentText, semibold = true))
            }
            problem?.let { SessionNotice(it, Modifier.padding(vertical = 8.dp)) }
            SessionPrimaryButton(TagCopy.DONE, onDone, Modifier.padding(top = 12.dp))
        }
    }
}

/** A name for a new tag, which [note] then gets, or another one for [tag], which can be deleted here too. */
@Composable
internal fun TagEditor(tag: LibraryTag?, note: LowercaseUuid?, actions: NoteActions, onDone: () -> Unit) {
    val id = tag?.let { LowercaseUuid.parse(it.id) }
    val field = remember { TextFieldState(tag?.name.orEmpty()) }
    var problem by remember { mutableStateOf<String?>(null) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    LaunchedEffect(field) { snapshotFlow { field.text.toString() }.drop(1).collect { problem = null } }
    fun ended(answer: String?) {
        problem = answer
        if (answer == null) onDone()
    }
    fun save() {
        val name = field.text.toString()
        ended(if (id == null) actions.createTag(name, note) else actions.renameTag(id, name))
    }
    Dialog(onDone) {
        SessionCard(if (tag == null) TagCopy.NEW else TagCopy.EDIT, body = null) {
            Column {
                SessionField(TagCopy.NAME, field, contentType = null, Modifier.focusRequester(focus), keyboard = KeyboardType.Text, imeAction = ImeAction.Done, onImeAction = ::save)
                problem?.let { SessionNotice(it, Modifier.padding(top = 8.dp)) }
                SessionPrimaryButton(if (tag == null) TagCopy.CREATE else TagCopy.SAVE, ::save, Modifier.padding(top = 20.dp, bottom = 8.dp))
                if (id != null) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                    TextButton(TagCopy.DELETE, { ended(actions.deleteTag(id)) }, color = Theme.colors.destructive)
                }
                SessionQuietButton(TagCopy.CANCEL, onDone)
            }
        }
    }
}
