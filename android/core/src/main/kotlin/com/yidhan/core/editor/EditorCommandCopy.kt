package com.yidhan.core.editor

import com.yidhan.core.notehtml.HeadingLevel

/** The names of the toolbar's commands (`EditorToolbar` in `NoteEditorView.swift`), for a screen reader. */
object EditorCommandCopy {
    const val PARAGRAPH = "Paragraph"
    const val BULLET_LIST = "Bullet list"
    const val NUMBERED_LIST = "Numbered list"
    const val CHECKLIST = "Checklist"
    const val INDENT = "Indent"
    const val OUTDENT = "Outdent"
    const val BOLD = "Bold"
    const val ITALIC = "Italic"
    const val UNDERLINE = "Underline"
    const val STRIKE = "Strikethrough"
    const val CODE = "Inline code"
    const val HIGHLIGHT = "Highlight"
    const val LINK = "Link"
    const val QUOTE = "Quote"
    const val CODE_BLOCK = "Code block"
    const val RULE = "Rule"
    const val ALIGN_CENTER = "Align center"
    const val LINE_BREAK = "Line break"
    const val UNDO = "Undo"
    const val REDO = "Redo"

    /** What a screen reader offers in a checklist's item. It cannot reach the box. */
    const val CHECK = "Check"
    const val UNCHECK = "Uncheck"

    // The Link dialog (`LinkCopy` in `LinkSheet.swift`).
    const val ADD_LINK = "Add link"
    const val EDIT_LINK = "Edit link"
    const val LINK_ADDRESS = "Link address"
    const val LINK_PLACEHOLDER = "https://example.com"
    const val SAVE_LINK = "Save link"
    const val REMOVE_LINK = "Remove link"
    const val OPEN_LINK = "Open link"
    const val CANCEL = "Cancel"

    fun heading(level: HeadingLevel) = "Heading ${level.number}"
}
