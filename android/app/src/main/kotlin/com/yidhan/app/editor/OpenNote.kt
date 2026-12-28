package com.yidhan.app.editor

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.PersistableBundle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yidhan.app.share.SharedWords
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.editor.EditableNote
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.NoteHtmlParser
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.AutosaveState
import com.yidhan.core.store.NoteAutosaver
import com.yidhan.core.store.NoteDraft
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.NoteWriteStore
import com.yidhan.core.store.SaveFailure
import kotlinx.coroutines.CoroutineScope

/**
 * One note open for editing: its title, its body and the autosaver under both, wired together.
 * What the banner of a failed save shows is here too (`NoteScreen.swift`).
 *
 * Whoever opens it closes it: [NoteAutosaver.flush] when the app leaves the screen and before a
 * lock, [NoteAutosaver.close] when the reader leaves the note. While those return false, words
 * on screen are not stored.
 */
class OpenNote internal constructor(
    private val context: Context,
    note: NoteForEditing,
    colors: EditorColors,
    store: NoteWriteStore,
    keys: () -> HeldKeys?,
    scope: CoroutineScope,
    scale: Float = 1f,
) {
    val title = NoteTitleEditText(context, note.title, colors, scale)
    val editor = NoteEditText(context, note.body, colors, scale)

    /** The title and the body are encrypted and saved as one, so a word composing in either one waits. */
    private val draft = object : NoteDraft {
        // Both only go up, so no two versions have the same sum.
        override val version get() = title.version + editor.version

        override fun settle() {
            title.settle()
            takeTitle()
            editor.settle()
        }

        override fun takeSave(): EditorSave = if (title.isComposing) EditorSave.Composing else editor.takeSave()
    }

    val saver = NoteAutosaver(note, draft, store, keys, scope)

    /** Another device moved the note to the trash while words were being written. They are saved there. */
    var isInTrash by mutableStateOf(false)
        internal set

    /** True while another text is put on screen, which is no edit. */
    private var isShowing = false

    /** The words Copy put on the clipboard are the words on screen, so the banner can go. */
    private var isCopied by mutableStateOf(false)

    /** The clipboard refused the words. */
    var copyFailed by mutableStateOf(false)
        private set

    init {
        title.onEdit = {
            takeTitle()
            edited()
        }
        title.onReturn = {
            editor.requestFocus()
            editor.setSelection(0)
        }
        editor.onEdit = ::edited
    }

    private fun takeTitle() {
        if (!isShowing && !title.isComposing) saver.title = title.title
    }

    private fun edited() {
        if (isShowing) return
        isCopied = false
        saver.edited()
    }

    /**
     * Why the words on screen are not saved, for [FailedSaveBanner], or null when the banner has
     * nothing to say. Copy takes it away, as on the web. The next edit, or Retry, brings it back
     * while the save still fails.
     */
    fun failure(state: AutosaveState): SaveFailure? = (state as? AutosaveState.Failed)?.failure.takeUnless { isCopied }

    /** Saves the words on screen now, not those of the save that failed. */
    fun retry(): Boolean {
        isCopied = false
        copyFailed = false
        return saver.retry()
    }

    /**
     * Shows [newer], another device's version of this note, title and body. False, with nothing
     * changed, while the screen holds words the store does not: the next save then finds the conflict.
     */
    fun adopt(newer: NoteForEditing): Boolean {
        check(newer.noteId == saver.note.noteId)
        // Most keyboards hold the word at the caret as composing, typed or not.
        draft.settle()
        if (saver.adopt(newer.title, newer.body.storedHtml) { show(newer.title, newer.body) }) return true
        saver.wordEnded()
        return false
    }

    private fun show(words: String, body: EditableNote) {
        isShowing = true
        try {
            title.replace(words)
            editor.replaceNote(body)
        } finally {
            isShowing = false
        }
    }

    /** Puts back words this note's last screen could not save, as an edit. False when they do not open, and nothing has changed. */
    fun restore(words: NoteText): Boolean {
        // The editor wrote them, so they open.
        val body = openNote(words.content) as? NoteOpening.Editable ?: return false
        show(words.title, body.note)
        saver.restore(words)
        return true
    }

    /** The words on screen, for a PDF, a printed page or the clipboard. */
    fun words(): SharedWords {
        draft.settle()
        saver.wordEnded()
        val text = editor.copyText(title.title)
        return SharedWords(title.title, NoteHtmlParser.parse(editor.html())) { text }
    }

    /** Takes the words off the screen when the vault locks. Close [saver] first. */
    internal fun wipe() = show("", (openNote("") as NoteOpening.Editable).note)

    /** Puts the words on screen on the clipboard, as plain text. They stay on screen. */
    fun copy(): Boolean {
        draft.settle()
        saver.wordEnded()
        val clip = ClipData.newPlainText("Yidhan", editor.copyText(title.title))
        // Android's clipboard preview then hides the note's words. ClipDescription.EXTRA_IS_SENSITIVE, by its value.
        clip.description.extras = PersistableBundle().apply { putBoolean("android.content.extra.IS_SENSITIVE", true) }
        copyFailed = try {
            context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
            false
        } catch (_: RuntimeException) {
            // A note of some hundred thousand characters is more than the clipboard takes.
            true
        }
        isCopied = !copyFailed
        return isCopied
    }

    internal fun setColors(colors: EditorColors) {
        title.setColors(colors)
        editor.setColors(colors)
    }
}
