package com.yidhan.app.editor

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.PersistableBundle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yidhan.core.editor.EditorSave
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
) {
    val title = NoteTitleEditText(context, note.title, colors)
    val editor = NoteEditText(context, note.body, colors)

    /** The title and the body are encrypted and saved as one, so a word composing in either one waits. */
    private val draft = object : NoteDraft {
        override fun settle() {
            title.settle()
            takeTitle()
            editor.settle()
        }

        override fun takeSave(): EditorSave = if (title.isComposing) EditorSave.Composing else editor.takeSave()
    }

    val saver = NoteAutosaver(note, draft, store, keys, scope)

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
        if (!title.isComposing) saver.title = title.title
    }

    private fun edited() {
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

    /** Puts the words on screen on the clipboard, as plain text. They stay on screen. */
    fun copy(): Boolean {
        draft.settle()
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
