package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.library.NotePreview
import com.yidhan.core.notehtml.EditableBlock
import com.yidhan.core.notehtml.EditableDocument
import com.yidhan.core.notehtml.EditableInline
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.store.AutosaveState
import com.yidhan.core.store.SaveFailure

/** The words of the failed-save banner: the web's (`Editor.tsx`), and the iPhone's (`NoteScreenOpening.swift`). */
object NoteSaveCopy {
    const val NOT_SAVED = "Not saved"
    const val RETRY = "Retry"
    const val COPY = "Copy"
    const val COPY_FAILED = "Could not copy — select the text and copy it by hand."
    const val SAVED_HERE = "Saved here"
    const val SYNCED = "Synced"

    /** The question when the reader leaves while a save fails. The iPhone's: the web's tab keeps the words. */
    const val LEAVE_TITLE = "This note is not saved"
    const val LEAVE_BODY = "Your latest words are only on this screen. Copy them before you leave, or stay and retry."
    const val LEAVE_COPY = "Copy and leave"
    const val LEAVE_ANYWAY = "Leave without saving"
    const val STAY = "Stay"

    /**
     * The line that says where the words on screen are (`getSaveLabel` in `saveStatus.ts`). Both are
     * content hashes: [onScreen] of the words on screen, null while an edit waits for its save, and
     * [confirmed] of the words the server has confirmed, null when that is not known. "Synced" is this
     * one compare, and nothing else says it.
     */
    fun status(state: AutosaveState, onScreen: String?, confirmed: String?): String? = when {
        state is AutosaveState.Failed -> NOT_SAVED
        onScreen == null -> null
        onScreen == confirmed -> SYNCED
        else -> SAVED_HERE
    }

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
 * heading and list item. A checklist's item starts with "[x] " or "[ ] ". A nested list is two
 * spaces further in. A hard break starts a new line. Each line of a quote starts with "> ", a rule
 * is "---", and code is as it is. What else is in an item goes under its text, as far in. The marks are dropped.
 */
internal object NoteCopyText {
    fun text(title: String, document: EditableDocument): String {
        return title.ifEmpty { NotePreview.UNTITLED } + "\n\n" + NoteValidation.ecmaScriptTrim(document.blocks.flatMap(::block).joinToString("\n"))
    }

    private fun block(block: EditableBlock): List<String> = when (block) {
        is EditableBlock.Paragraph -> listOf(line(block.content))
        is EditableBlock.Heading -> listOf(line(block.content))
        is EditableBlock.ItemList -> list(block, "")
        is EditableBlock.Quote -> block.blocks.flatMap(::block).joinToString("\n").split('\n').map { "> $it" }
        is EditableBlock.Code -> listOf(block.text)
        EditableBlock.Rule -> listOf("---")
    }

    private fun list(list: EditableBlock.ItemList, indent: String): List<String> = list.items.flatMapIndexed { i, item ->
        val marker = when (list.kind) {
            ListKind.BULLET -> "• "
            ListKind.ORDERED -> "${i + 1}. "
            ListKind.TASK -> if (item.checked) "[x] " else "[ ] "
        }
        listOf(indent + marker + line(item.content)) + item.blocks.flatMap { inside ->
            if (inside is EditableBlock.ItemList) list(inside, "$indent  ")
            else block(inside).joinToString("\n").split('\n').map { indent + it }
        }
    }

    private fun line(content: List<EditableInline>) = content.joinToString("") {
        when (it) {
            is EditableInline.Text -> it.text
            is EditableInline.HardBreak -> "\n"
        }
    }
}
