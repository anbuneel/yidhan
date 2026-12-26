package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableBlock
import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.FidelityGate
import com.yidhan.core.notehtml.FidelityResult
import com.yidhan.core.notehtml.NoteHtmlSerializer
import com.yidhan.core.notehtml.ReadOnlyReason

/**
 * A note the editor may open: its stored HTML, and the model that serializes back to exactly
 * that HTML. Only [openNote] makes one. A note the gate refused is a [NoteOpening.ReadOnly],
 * which holds no document, so there is nothing to hand the editor and nothing to save.
 */
class EditableNote internal constructor(val storedHtml: String, val document: EditableDocument)

/** What opening a note gives: something the editor can take, or the reason it cannot. */
sealed interface NoteOpening {
    class Editable(val note: EditableNote) : NoteOpening
    data class ReadOnly(val reason: ReadOnlyReason) : NoteOpening
}

/** The one way to get an [EditableNote]. */
fun openNote(storedHtml: String): NoteOpening = when (val result = FidelityGate.check(storedHtml)) {
    is FidelityResult.ReadOnly -> NoteOpening.ReadOnly(result.reason)
    is FidelityResult.Editable ->
        if (result.document.blocks.any { it is EditableBlock.ItemList }) NoteOpening.ReadOnly(ReadOnlyReason.LIST)
        else NoteOpening.Editable(EditableNote(storedHtml, result.document))
}

/**
 * Decides whether the editor's document differs from what is stored, and gives the HTML to
 * save only when it does. `serializeForSave` may change a note nobody edited (it adds a last
 * paragraph, for one), so an unedited note never reaches it.
 */
internal class EditorChangeTracker(
    note: EditableNote,
    private val serializeForSave: (EditableDocument) -> String = NoteHtmlSerializer::serializeForSave,
) {
    private var baseline = note.storedHtml
    /** False while [baseline] is the note as opened: the save rules are not applied to compare with it. */
    private var saved = false

    fun isChanged(document: EditableDocument): Boolean =
        (if (saved) serializeForSave(document) else NoteHtmlSerializer.serialize(document)) != baseline

    /** The HTML to store, which is then the new baseline, or null when nothing changed. */
    fun takeSave(document: EditableDocument): String? {
        if (!isChanged(document)) return null
        return serializeForSave(document).also {
            baseline = it
            saved = true
        }
    }
}
