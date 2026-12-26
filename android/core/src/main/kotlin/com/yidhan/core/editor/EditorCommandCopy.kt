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
    const val LINE_BREAK = "Line break"
    const val UNDO = "Undo"
    const val REDO = "Redo"

    /** What a screen reader offers in a checklist's item. It cannot reach the box. */
    const val CHECK = "Check"
    const val UNCHECK = "Uncheck"

    fun heading(level: HeadingLevel) = "Heading ${level.number}"
}
