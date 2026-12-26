package com.yidhan.core.editor

/** What there is to save now. */
sealed interface EditorSave {
    /** The note is what is stored, or what was last given out to save. */
    data object Unchanged : EditorSave

    /** A keyboard is still changing a word. Wait, or end the word first and ask again. */
    data object Composing : EditorSave

    data class Html(val html: String) : EditorSave
}
