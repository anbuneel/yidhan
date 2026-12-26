package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.NoteHtmlSerializer

/** What there is to save now. */
sealed interface EditorSave {
    /** The note is what is stored, or what was last given out to save. */
    data object Unchanged : EditorSave

    /** A keyboard is still changing a word. Wait, or end the word first and ask again. */
    data object Composing : EditorSave

    data class Html(val html: String) : EditorSave
}

/**
 * One open note: the engine over the text view, and the test for "changed".
 *
 * Changed is never a flag that an event sets. It is a compare of the note against the stored
 * HTML, made when asked. So moving the caret, selecting, or choosing bold with nothing typed
 * cannot make a note changed, and undoing back to the opened text reads as unchanged.
 */
class EditorSession internal constructor(
    note: EditableNote,
    private val buffer: EditorBuffer,
    private val serializeForSave: (EditableDocument) -> String,
) {
    constructor(note: EditableNote, buffer: EditorBuffer) : this(note, buffer, NoteHtmlSerializer::serializeForSave)

    val engine = EditorEngine(buffer)
    private var tracker = EditorChangeTracker(note, serializeForSave)

    init {
        engine.load(note.document)
    }

    /**
     * The HTML to store, which then counts as saved. Never while a word is composing: the word
     * may be half finished, or may be one the keyboard only took over from the note.
     */
    fun takeSave(): EditorSave {
        if (buffer.isComposing) return EditorSave.Composing
        return tracker.takeSave(engine.document)?.let(EditorSave::Html) ?: EditorSave.Unchanged
    }

    /** The words on screen, as [takeSave] would give them. They do not count as saved. */
    fun html(): String = serializeForSave(engine.document)

    /** The words on screen as plain text, under [title], for the Copy button of a failed save. */
    fun copyText(title: String): String = NoteCopyText.text(title, engine.document)

    /**
     * Shows another stored version of the note, from outside the editor. It is the new
     * baseline, so it is not saved back, and undo cannot bring the replaced text back.
     */
    fun replaceNote(note: EditableNote) {
        engine.load(note.document)
        tracker = EditorChangeTracker(note, serializeForSave)
    }
}
