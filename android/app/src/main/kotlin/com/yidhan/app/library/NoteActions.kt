package com.yidhan.app.library

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.FadedNote
import com.yidhan.core.library.LibraryBuilder
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.NoteActionCopy
import com.yidhan.core.library.TagCopy
import com.yidhan.core.library.TagNameProblem
import com.yidhan.store.ChangeRefusedException
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.deletePermanently
import com.yidhan.store.deleteTag
import com.yidhan.store.fadedRows
import com.yidhan.store.moveToTrash
import com.yidhan.store.removeTag
import com.yidhan.store.renameTag
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.setPinned
import java.time.Instant
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What the "Faded notes" screen shows. */
sealed interface FadedNotes {
    data object Loading : FadedNotes
    data object Failed : FadedNotes
    data class Loaded(val notes: List<FadedNote>) : FadedNotes
}

/**
 * Pin, tags, trash and delete, for the screens of an account that may edit (`NoteActions.swift`).
 *
 * Each change is one call of [SyncedNotes.change], or of [SyncedNotes.changeMany] for many notes, and nothing waits for the network. A note in
 * conflict can be changed too, as on the web, and stays in conflict. Only a delete for good asks about
 * the conflict instead. For an account that may not
 * edit no store is open, so a change does nothing but say that it was not saved. Its screens
 * have no control that calls this.
 *
 * On the session's thread, like [SyncedNotes].
 */
class NoteActions internal constructor(private val notes: SyncedNotes, private val scope: CoroutineScope, private val work: CoroutineContext) {
    /** A line after an action. [undo] is the note whose trash it can take back. */
    class Notice(val text: String, val undo: LowercaseUuid? = null)

    var notice by mutableStateOf<Notice?>(null)
        private set

    fun dismiss(shown: Notice) {
        if (notice === shown) notice = null
    }

    private fun now() = System.currentTimeMillis()

    /** Null when it is done, or already was. Else what to say, and nothing has changed. */
    private fun change(note: LowercaseUuid?, otherwise: String = NoteActionCopy.NOT_SAVED, body: (LocalNoteDatabase) -> Unit): String? = try {
        notes.change(note, body)
        null
    } catch (error: Exception) {
        problem(error, otherwise)
    }

    private fun problem(error: Exception, otherwise: String): String = when (error) {
        is ChangeRefusedException -> when (error.reason) {
            ChangeRefusedException.Reason.TAG_NAME_EMPTY -> TagCopy.problem(TagNameProblem.EMPTY)
            ChangeRefusedException.Reason.TAG_NAME_TOO_LONG -> TagCopy.problem(TagNameProblem.TOO_LONG)
            ChangeRefusedException.Reason.TAG_NAME_TAKEN -> TagCopy.problem(TagNameProblem.TAKEN)
            ChangeRefusedException.Reason.NOTE_IN_CONFLICT -> NoteActionCopy.DELETE_IN_CONFLICT
            else -> otherwise
        }
        is LocalStoreException -> if (error.reason == LocalStoreException.Reason.DATABASE_BEHIND) LibraryCopy.EDITING_OFF else otherwise
        else -> otherwise
    }

    /** Says what went wrong, or [done]. */
    private fun tell(problem: String?, done: Notice? = null) {
        (problem?.let { Notice(it) } ?: done)?.let { notice = it }
    }

    // Notes

    fun setPinned(id: LowercaseUuid, isPinned: Boolean) = tell(change(id) { it.setPinned(id, isPinned, now()) })

    /**
     * Saves the note first when it is open, and closes it after. When its words cannot be saved it
     * stays open and out of the trash: they are nowhere else.
     */
    fun moveToTrash(id: LowercaseUuid) {
        if (!notes.saveOpen(id)) return
        val problem = change(id) {
            it.moveToTrash(id, now())
            notes.closeTrashed(id)
        }
        tell(problem, Notice(NoteActionCopy.MOVED, undo = id))
    }

    fun undoTrash(id: LowercaseUuid) = restore(id, NoteActionCopy.UNDO_FAILED)

    fun restore(id: LowercaseUuid, otherwise: String = NoteActionCopy.RESTORE_FAILED) =
        tell(change(id, otherwise) { it.restoreFromTrash(id, now()) }, Notice(NoteActionCopy.RESTORED))

    /**
     * For good, once the reader has said so. A note in conflict stays, and its conflict opens: the other
     * device's version would go too.
     */
    fun deletePermanently(id: LowercaseUuid) {
        val problem = change(id, NoteActionCopy.DELETE_FAILED) { it.deletePermanently(id, now()) }
        if (problem == NoteActionCopy.DELETE_IN_CONFLICT && notes.askAbout(id)) return
        tell(problem, Notice(NoteActionCopy.DELETED))
    }

    /** The notes the reader was asked about, and no other. Those in conflict stay, and the first one's conflict opens. */
    fun deletePermanently(ids: List<LowercaseUuid>) {
        scope.launch {
            val problem = try {
                val inConflict = notes.changeMany({ it.deletePermanently(ids, now()) })
                if (inConflict.isNotEmpty() && notes.askAbout(inConflict.first())) return@launch
                NoteActionCopy.DELETE_IN_CONFLICT.takeIf { inConflict.isNotEmpty() }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                problem(error, NoteActionCopy.DELETE_ALL_FAILED)
            }
            // Behind a lock nobody is told.
            if (notes.held() != null) tell(problem, Notice(NoteActionCopy.ALL_DELETED))
        }
    }

    // Tags. Each returns what to say in its dialog, or null when it is done.

    fun setTag(tag: LowercaseUuid, note: LowercaseUuid, isOn: Boolean): String? =
        change(note) { if (isOn) it.addTag(tag, note, now()) else it.removeTag(tag, note, now()) }

    /** Makes a tag, and puts it on [note]. */
    fun createTag(name: String, note: LowercaseUuid?): String? {
        var made: LowercaseUuid? = null
        return change(null, TagCopy.SAVE_FAILED) { made = it.createTag(name, now()) } ?: made?.let { tag -> note?.let { setTag(tag, it, isOn = true) } }
    }

    fun renameTag(tag: LowercaseUuid, name: String): String? = change(null, TagCopy.SAVE_FAILED) { it.renameTag(tag, name, now()) }

    /** With no question, as on the web. The notes stay. */
    fun deleteTag(tag: LowercaseUuid): String? = change(null, TagCopy.DELETE_FAILED) { it.deleteTag(tag, now()) }

    // The trash

    var faded by mutableStateOf<FadedNotes>(FadedNotes.Loading)
        private set
    private var isFadedOpen = false
    private var reading: Job? = null

    /** The trash is on screen, and follows every change until [closeFaded]. */
    fun openFaded() {
        isFadedOpen = true
        readFaded()
    }

    /** Its notes leave memory. */
    fun closeFaded() {
        isFadedOpen = false
        reading?.cancel()
        faded = FadedNotes.Loading
    }

    internal fun storeChanged() {
        if (isFadedOpen) readFaded()
    }

    private fun readFaded() {
        reading?.cancel()
        val held = notes.held() ?: return
        val store = notes.openStore
        reading = scope.launch {
            val read = try {
                withContext(work) { FadedNotes.Loaded(LibraryBuilder.faded(checkNotNull(store).fadedRows(Instant.now()), held.keys, held.userId)) }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                FadedNotes.Failed
            }
            // A lock can wipe the keys while this reads.
            if (isFadedOpen && notes.held()?.keys === held.keys) faded = read
        }
    }

    /** The vault has locked. */
    internal fun cleared() {
        closeFaded()
        notice = null
    }
}
