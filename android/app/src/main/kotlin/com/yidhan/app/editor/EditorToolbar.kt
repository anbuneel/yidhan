package com.yidhan.app.editor

import androidx.annotation.DrawableRes
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.library.Icon
import com.yidhan.app.library.sans
import com.yidhan.app.library.serif
import com.yidhan.app.theme.Theme
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorCommandCopy
import com.yidhan.core.editor.EditorLinkTarget
import com.yidhan.core.editor.TypingState
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind

/** What the toolbar shows of the editor. It depends on the caret, so it is read again on every move. */
private data class ToolbarState(val typing: TypingState, val canIndent: Boolean, val canAlign: Boolean, val canUndo: Boolean, val canRedo: Boolean) {
    constructor(editor: NoteEditText) : this(editor.typingState, editor.canIndent, editor.canAlign, editor.canUndo, editor.canRedo)

    val list get() = typing.block.innerList
}

/**
 * The formatting bar under [editor], in the iPhone's order (`EditorToolbar` in
 * `NoteEditorView.swift`). It scrolls sideways. A button that is on where the caret is is filled.
 */
@Composable
fun EditorToolbar(editor: NoteEditText, modifier: Modifier = Modifier) {
    var state by remember(editor) { mutableStateOf(ToolbarState(editor)) }
    DisposableEffect(editor) {
        editor.onStateChange = { state = ToolbarState(editor) }
        onDispose { editor.onStateChange = {} }
    }
    // The dialog is here, so that every screen with the toolbar has it.
    var link by remember(editor) { mutableStateOf<EditorLinkTarget?>(null) }
    DisposableEffect(editor) {
        editor.onLinkKey = { if (editor.typingState.block.holdsMarks) link = editor.linkTarget() }
        onDispose { editor.onLinkKey = {} }
    }
    link?.let { target -> LinkDialog(target, onSave = { editor.setLink(it, target) }, onClose = { link = null }) }
    val block = state.typing.block
    Column(modifier.fillMaxWidth()) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Theme.colors.glassBorder))
        Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Choice(EditorCommandCopy.PARAGRAPH, block is EditorBlock.Paragraph, editor::setParagraph) { Letters("P", it) }
            for (level in HeadingLevel.entries) {
                Choice(EditorCommandCopy.heading(level), (block as? EditorBlock.Heading)?.level == level, { editor.toggleHeading(level) }) { Letters("H${level.number}", it) }
            }
            Divider()
            Choice(EditorCommandCopy.BULLET_LIST, state.list == ListKind.BULLET, { editor.toggleList(ListKind.BULLET) }) { Symbol(R.drawable.ic_list, it) }
            Choice(EditorCommandCopy.NUMBERED_LIST, state.list == ListKind.ORDERED, { editor.toggleList(ListKind.ORDERED) }) { Symbol(R.drawable.ic_list_numbered, it) }
            Choice(EditorCommandCopy.CHECKLIST, state.list == ListKind.TASK, { editor.toggleList(ListKind.TASK) }) { Symbol(R.drawable.ic_checklist, it) }
            Command(EditorCommandCopy.INDENT, R.drawable.ic_indent, state.canIndent, editor::indent)
            Command(EditorCommandCopy.OUTDENT, R.drawable.ic_outdent, state.list != null, editor::outdent)
            Divider()
            Choice(EditorCommandCopy.BOLD, EditableMark.BOLD in state.typing.marks, { editor.toggleMark(EditableMark.BOLD) }) { Letters("B", it) }
            Choice(EditorCommandCopy.ITALIC, EditableMark.ITALIC in state.typing.marks, { editor.toggleMark(EditableMark.ITALIC) }) {
                BasicText("I", style = serif(18, 22, it).copy(fontStyle = FontStyle.Italic))
            }
            Choice(EditorCommandCopy.UNDERLINE, EditableMark.UNDERLINE in state.typing.marks, { editor.toggleMark(EditableMark.UNDERLINE) }) { Letters("U", it, TextDecoration.Underline) }
            Choice(EditorCommandCopy.STRIKE, EditableMark.STRIKE in state.typing.marks, { editor.toggleMark(EditableMark.STRIKE) }) { Letters("S", it, TextDecoration.LineThrough) }
            Choice(EditorCommandCopy.CODE, EditableMark.CODE in state.typing.marks, { editor.toggleMark(EditableMark.CODE) }) { Symbol(R.drawable.ic_code, it) }
            Choice(EditorCommandCopy.HIGHLIGHT, EditableMark.HIGHLIGHT in state.typing.marks, { editor.toggleMark(EditableMark.HIGHLIGHT) }) { Symbol(R.drawable.ic_highlight, it) }
            Choice(EditorCommandCopy.LINK, state.typing.link != null, { editor.onLinkKey() }) { Symbol(R.drawable.ic_link, it) }
            Choice(EditorCommandCopy.QUOTE, state.typing.isQuoted, editor::toggleQuote) { Symbol(R.drawable.ic_quote, it) }
            Choice(EditorCommandCopy.CODE_BLOCK, block is EditorBlock.Code, editor::toggleCodeBlock) { Symbol(R.drawable.ic_code_block, it) }
            Command(EditorCommandCopy.RULE, R.drawable.ic_rule, true, editor::insertRule)
            Choice(EditorCommandCopy.ALIGN_CENTER, state.typing.isCentred, editor::toggleCenter, state.canAlign) { Symbol(R.drawable.ic_align_center, it) }
            Command(EditorCommandCopy.LINE_BREAK, R.drawable.ic_line_break, true, editor::insertHardBreak)
            Divider()
            Command(EditorCommandCopy.UNDO, R.drawable.ic_undo, state.canUndo, editor::undo)
            Command(EditorCommandCopy.REDO, R.drawable.ic_redo, state.canRedo, editor::redo)
        }
    }
}

private val chip = RoundedCornerShape(8.dp)

@Composable
private fun Divider() = Box(Modifier.padding(horizontal = 4.dp).width(1.dp).height(22.dp).background(Theme.colors.glassBorder))

@Composable
private fun Letters(text: String, color: Color, line: TextDecoration = TextDecoration.None) =
    BasicText(text, style = sans(16, 20, color, semibold = true).copy(textDecoration = line))

@Composable
private fun Symbol(@DrawableRes icon: Int, color: Color) = Icon(icon, null, color, Modifier.size(22.dp))

/** A format that is on or off where the caret is. */
@Composable
private fun Choice(label: String, isOn: Boolean, onClick: () -> Unit, isEnabled: Boolean = true, content: @Composable (color: Color) -> Unit) = Box(
    Modifier.defaultMinSize(48.dp, 48.dp).clip(chip).toggleable(isOn, isEnabled, Role.Button) { onClick() }.semantics { contentDescription = label },
    contentAlignment = Alignment.Center,
) {
    // The letters are a picture of the command, not its name.
    Box(
        Modifier.clearAndSetSemantics {}.alpha(if (isEnabled) 1f else 0.4f).defaultMinSize(38.dp, 38.dp).background(if (isOn) Theme.colors.accent else Color.Transparent, chip).padding(horizontal = 6.dp),
        contentAlignment = Alignment.Center,
    ) { content(if (isOn) Theme.colors.onAccent else Theme.colors.textSecondary) }
}

@Composable
private fun Command(label: String, @DrawableRes icon: Int, isEnabled: Boolean, onClick: () -> Unit) = Box(
    Modifier.size(48.dp).clip(chip).clickable(enabled = isEnabled, role = Role.Button, onClick = onClick).semantics { contentDescription = label },
    contentAlignment = Alignment.Center,
) { Box(Modifier.alpha(if (isEnabled) 1f else 0.4f)) { Symbol(icon, Theme.colors.textSecondary) } }
