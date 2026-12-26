package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.FidelityGate
import com.yidhan.core.notehtml.FidelityResult
import com.yidhan.core.notehtml.ReadOnlyReason

class EditableNote internal constructor(val storedHtml: String, val document: EditableDocument)

sealed interface NoteOpening {
    class Editable(val note: EditableNote) : NoteOpening
    data class ReadOnly(val reason: ReadOnlyReason) : NoteOpening
}

fun openNote(storedHtml: String): NoteOpening = when (val result = FidelityGate.check(storedHtml)) {
    is FidelityResult.ReadOnly -> NoteOpening.ReadOnly(result.reason)
    is FidelityResult.Editable -> NoteOpening.Editable(EditableNote(storedHtml, result.document))
}
