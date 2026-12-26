package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.library.NotePreview
import com.yidhan.core.notehtml.EditableBlock
import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableInline
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.store.SaveFailure

/** The words of the failed-save banner: the web's (`Editor.tsx`), and the iPhone's (`NoteScreenOpening.swift`). */
object NoteSaveCopy {
    const val NOT_SAVED = "Not saved"
    const val RETRY = "Retry"
    const val COPY = "Copy"
    const val COPY_FAILED = "Could not copy — select the text and copy it by hand."

    /** The line under "Not saved", when there is something the reader can do besides Retry. */
    fun detail(failure: SaveFailure): String? = when (failure) {
        SaveFailure.LOCKED -> "Unlock your notes before retrying. You can copy this draft."
        SaveFailure.TITLE_TOO_LONG -> "Title must be less than ${NoteValidation.MAX_TITLE_LENGTH} characters"
        SaveFailure.CONTENT_TOO_LONG -> "Content must be less than ${NoteValidation.MAX_CONTENT_LENGTH} characters"
        SaveFailure.BROKEN_CHARACTER -> "The note holds half of an emoji. Delete it and retry."
        SaveFailure.WRITE_FAILED -> null
    }
}

/**
 * What Copy puts on the clipboard after a failed save (`NoteCopyText.swift`, the web's
 * `noteClipboard.ts`): the title or "Untitled", an empty line, then one line for each paragraph,
 * heading and list item. A nested list is two spaces further in. A hard break starts a new
 * line. The marks are dropped.
 */
internal object NoteCopyText {
    fun text(title: String, document: EditableDocument): String {
        val lines = document.blocks.flatMap { block ->
            when (block) {
                is EditableBlock.Paragraph -> listOf(line(block.content))
                is EditableBlock.Heading -> listOf(line(block.content))
                is EditableBlock.ItemList -> list(block, "")
            }
        }
        return title.ifEmpty { NotePreview.UNTITLED } + "\n\n" + NoteValidation.ecmaScriptTrim(lines.joinToString("\n"))
    }

    private fun list(list: EditableBlock.ItemList, indent: String): List<String> = list.items.flatMapIndexed { i, item ->
        val marker = if (list.kind == ListKind.ORDERED) "${i + 1}. " else "• "
        listOf(indent + marker + line(item.content)) + item.lists.flatMap { list(it, "$indent  ") }
    }

    private fun line(content: List<EditableInline>) = content.joinToString("") {
        when (it) {
            is EditableInline.Text -> it.text
            is EditableInline.HardBreak -> "\n"
        }
    }
}
