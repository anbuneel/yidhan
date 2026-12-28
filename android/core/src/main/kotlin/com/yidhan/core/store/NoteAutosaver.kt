package com.yidhan.core.store

import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.session.HeldKeys
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/** What the autosaver needs from the editor of the open note. */
interface NoteDraft {
    /**
     * Goes up with every change of the title or the body on screen, whoever makes it, also when nobody
     * hears of an edit. Asking costs nothing, however long the note is.
     */
    val version: Int

    /**
     * Ends the word a keyboard is composing. Most keyboards keep the last word composing until a
     * space, so without this the last word would be missing when the note is left.
     */
    fun settle()

    /** The HTML to store, if there is any. It then counts as handed over and is not given again. */
    fun takeSave(): EditorSave
}

/** Never "Synced": this is about this device only. */
sealed interface AutosaveState {
    /** Nothing saved since the note opened. */
    data object Idle : AutosaveState

    /** In the local store and in the queue. Not sent. */
    data object SavedOnDevice : AutosaveState

    /** Not saved. The words are still on screen; [NoteAutosaver.retry] tries again. */
    data class Failed(val failure: SaveFailure) : AutosaveState
}

/**
 * Saves one open note: a moment after an edit, and at once when the reader leaves it, when the
 * app goes to the background and before a lock wipes the keys (`NoteAutosaver.swift`; the
 * autosave in `src/components/Editor.tsx`).
 *
 * It belongs to one note for its whole life, so words typed here are never saved to another.
 *
 * Not thread-safe, like the session. Make it, and call it, on the session's thread; [scope] must
 * run there too. A save runs whole on that thread, and lock and sign-out wipe the keys on it, so
 * neither can come in the middle.
 */
class NoteAutosaver(
    val note: NoteForEditing,
    private val draft: NoteDraft,
    private val store: NoteWriteStore,
    /** The keys at the time of the save: [com.yidhan.core.session.VaultKeyHolder.held]. */
    private val keys: () -> HeldKeys?,
    private val scope: CoroutineScope,
    /** Milliseconds since 1970. */
    private val now: () -> Long = System::currentTimeMillis,
) {
    private val mutableState = MutableStateFlow<AutosaveState>(AutosaveState.Idle)
    val state: StateFlow<AutosaveState> = mutableState.asStateFlow()

    private val mutableSavedVersion = MutableStateFlow(draft.version)

    /** The [NoteDraft.version] whose words are the ones in the store. No other version has been compared with them. */
    val savedVersion: StateFlow<Int> = mutableSavedVersion.asStateFlow()

    /**
     * Whether the words on screen are the ones in the store. False from a change until its save, and
     * no edit has to be told for that. [state] does not tell: two saves in a row are the same state.
     */
    val isSaved: Boolean get() = draft.version == savedVersion.value && title == savedTitle

    /** The title as typed. Setting it is an edit. */
    var title: String = note.title
        set(value) {
            if (field == value) return
            field = value
            edited()
        }

    // What the store holds.
    private var savedTitle = note.title
    private var savedHtml = note.body.storedHtml
    private var isNew = note.isNew

    /**
     * Taken from the editor and not stored yet. It must outlast a failed save: the editor counts
     * it as handed over.
     */
    private var takenHtml: String? = null

    /** A save came due while a word was composing. It runs as soon as the word ends. */
    private var isDue = false
    private var isSettling = false
    private var isClosed = false
    private var debounce: Job? = null
    private var checkpoint: Job? = null

    /** Call after every edit, and when a word stops composing. */
    fun edited() {
        if (isClosed || isSettling) return
        if (isDue && save(isLeaving = false)) return stopTimers()
        debounce?.cancel()
        debounce = after(DEBOUNCE) { save(isLeaving = false) }
        if (checkpoint == null) {
            checkpoint = after(CHECKPOINT) {
                checkpoint = null
                save(isLeaving = false)
            }
        }
    }

    /**
     * Call after ending a word that a keyboard was composing, when that was no part of an edit. A save
     * that waited for the word runs now: nothing else would start it before the next edit.
     */
    fun wordEnded() {
        if (isDue && !isClosed) save(isLeaving = false)
    }

    /**
     * Saves now, the last word included: call it when the app goes to the background, and from
     * [com.yidhan.core.session.VaultKeyHolder.observeBeforeClear]. False when words are left
     * unsaved.
     */
    fun flush(): Boolean = saveNow(isLeaving = true)

    /** The reader leaves the note. Saves, and ignores every later edit. False as for [flush]. */
    fun close(): Boolean = flush().also { isClosed = true }

    /** Tries a failed save again. False as for [flush]. */
    fun retry(): Boolean = saveNow(isLeaving = false)

    /** Whether the screen holds words the store does not. */
    fun hasUnsavedWords(): Boolean = !take() || title != savedTitle || html() != savedHtml

    /** The words the store does not have, or null. */
    fun unsavedWords(): NoteText? = if (hasUnsavedWords()) NoteText(title, html()) else null

    /** Puts back words that an earlier screen of this note could not save. They are an edit. The caller shows them. */
    fun restore(words: NoteText) {
        takenHtml = words.content
        mutableSavedVersion.value = NO_VERSION
        title = words.title
        edited()
    }

    /**
     * Another device's newer copy of this note goes into the editor. [show] replaces the editor's
     * text, and runs only when this returns true. False, with nothing changed, while the screen holds
     * unsaved words.
     *
     * Skipping it loses words: the next change of the title would save the old body over the new.
     */
    fun adopt(title: String, storedHtml: String, show: () -> Unit = {}): Boolean {
        if (isClosed || hasUnsavedWords()) return false
        stopTimers()
        savedTitle = title
        savedHtml = storedHtml
        takenHtml = null
        // Equal to what is saved, so the edit this starts saves nothing.
        this.title = title
        show()
        stopTimers()
        mutableSavedVersion.value = draft.version
        if (state.value is AutosaveState.Failed) mutableState.value = AutosaveState.Idle
        return true
    }

    private fun saveNow(isLeaving: Boolean): Boolean {
        stopTimers()
        // Ending a word is an edit, which must not start the timers or a second save.
        isSettling = true
        try {
            draft.settle()
        } finally {
            isSettling = false
        }
        return save(isLeaving)
    }

    /** False while a word is composing. */
    private fun take(): Boolean {
        when (val taken = draft.takeSave()) {
            EditorSave.Unchanged -> Unit
            EditorSave.Composing -> return false
            is EditorSave.Html -> takenHtml = taken.html
        }
        return true
    }

    private fun html() = takenHtml ?: savedHtml

    private fun save(isLeaving: Boolean): Boolean {
        val version = draft.version
        isDue = !take()
        if (isDue) return false
        val title = title
        val html = html()
        if (title == savedTitle && html == savedHtml) {
            takenHtml = null
            mutableSavedVersion.value = version
            if (state.value is AutosaveState.Failed) mutableState.value = AutosaveState.Idle
            return true
        }
        // The web's leave rule: an empty draft never replaces words on the way out.
        if (isLeaving && isBlank(title, html) && !isBlank(savedTitle, savedHtml)) return true

        val held = keys() ?: return failed(SaveFailure.LOCKED)
        if (store.userId != note.userId) return failed(SaveFailure.WRITE_FAILED)
        try {
            store.apply(NoteSavePipeline.prepare(title, html, note, isNew, held, now()))
        } catch (error: NoteSaveException) {
            return failed(error.failure)
        } catch (_: Exception) {
            return failed(SaveFailure.WRITE_FAILED)
        }
        savedTitle = title
        savedHtml = html
        takenHtml = null
        isNew = false
        mutableSavedVersion.value = version
        mutableState.value = AutosaveState.SavedOnDevice
        return true
    }

    private fun failed(failure: SaveFailure): Boolean {
        mutableState.value = AutosaveState.Failed(failure)
        return false
    }

    private fun after(time: Duration, action: () -> Unit): Job = scope.launch {
        delay(time)
        action()
    }

    private fun stopTimers() {
        debounce?.cancel()
        debounce = null
        checkpoint?.cancel()
        checkpoint = null
    }

    companion object {
        private const val NO_VERSION = -1

        /** After the last edit, as in `Editor.tsx`. */
        val DEBOUNCE = 800.milliseconds

        /** While edits keep coming, as in `Editor.tsx`. */
        val CHECKPOINT = 10.seconds

        // One token at a time: the web's one pattern over the whole note can overflow Java's stack.
        private val BLANK_HTML = Regex("""\s+|</?p>|<br\s*/?>""")

        /** The web's `isBlank`: no title, and nothing but empty paragraphs. */
        internal fun isBlank(title: String, html: String): Boolean =
            NoteValidation.ecmaScriptTrim(title).isEmpty() && html.replace(BLANK_HTML, "").isEmpty()
    }
}
