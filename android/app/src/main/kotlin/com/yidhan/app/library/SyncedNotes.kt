package com.yidhan.app.library

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import com.yidhan.app.conflict.NoteConflicts
import com.yidhan.app.conflict.StoredConflicts
import com.yidhan.app.editor.OpenNote
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.DeviceNotes
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.PulledRows
import com.yidhan.core.notehtml.ReadOnlyReason
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.session.VaultKeyHolder
import com.yidhan.core.store.EditingPermission
import com.yidhan.core.store.KeptWords
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.NoteWrite
import com.yidhan.core.store.NoteWriteStore
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SchemaGuard
import com.yidhan.core.sync.SchemaVersionReader
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.NoteStanding
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.fields
import com.yidhan.store.libraryRows
import com.yidhan.store.saveOver
import com.yidhan.store.standing
import com.yidhan.store.sync.SyncEngine
import com.yidhan.store.sync.SyncPause
import com.yidhan.store.sync.hasWholeLibrary
import com.yidhan.store.sync.offerConflicts
import com.yidhan.store.sync.openConflicts
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** What sync needs of the server, for one user. */
class SyncServers(val pull: PullServer, val write: NoteWriteServer)

/** What opening a note on this device gives its screen. */
sealed interface NoteView {
    /** The editor on [note], which saves to [file]. */
    class Editor internal constructor(
        val note: NoteForEditing,
        val file: OpenNoteFile,
        /** Words an earlier screen could not save. They go back on screen as an edit. */
        val kept: KeptWords? = null,
    ) : NoteView

    /** The editor cannot keep this note byte for byte. */
    data class ReadOnly(val reason: ReadOnlyReason) : NoteView

    /** Another device changed it too, and the reader has not chosen yet. The choice goes to [conflicts]. */
    data class InConflict(val conflicts: NoteConflicts) : NoteView

    /** The database is behind this build, so nothing can be saved. */
    data object EditingOff : NoteView

    /** The disk failed. */
    data object Unreadable : NoteView

    /** It is not here any more, is in the trash, or does not decrypt. */
    data object Gone : NoteView
}

/** What the open note saves to (`EditorNoteStore`). It knows which version the words on screen were written over. */
class OpenNoteFile internal constructor(
    private val store: LocalNoteDatabase,
    /** That version's content hash. Null for a note that is not stored yet. */
    basedOn: String?,
    private val onSaved: () -> Unit,
) : NoteWriteStore {
    override val userId get() = store.userId

    var basedOn = basedOn
        internal set

    override fun apply(write: NoteWrite) {
        store.saveOver(write, basedOn)
        basedOn = write.encrypted.contentHash
        onSaved()
    }
}

/**
 * The notes on this device and their sync, for an account that may edit (`NoteSyncHost.swift`,
 * `SyncedNotes.swift`). Nothing is opened for any other account.
 *
 * It holds one store and the store's one [SyncEngine]. Both stay when the vault locks: they hold
 * ciphertext only. A sync runs after an unlock and on a manual refresh ([sync]), and what waits is
 * sent after each save. Syncs in the background, on reconnect and by the clock are not here yet
 * (plan session K5-5).
 *
 * It also knows the note that is open in the editor. That note is saved before a lock wipes the
 * keys, and taken off the screen after.
 *
 * Not thread-safe, like the session: call it on the session's thread, which [scope] runs on. Make
 * it before the first unlock. Only what [DeviceNotes] says may run elsewhere.
 */
class SyncedNotes(
    private val context: Context,
    private val keys: VaultKeyHolder,
    private val testAccount: TestAccountSetting,
    private val scope: CoroutineScope,
    /** Null when the build has no Supabase project, or does not let this user edit. */
    private val servers: (LowercaseUuid) -> SyncServers?,
    private val schema: SchemaVersionReader,
    private val isOnline: () -> Boolean,
    /** Where the disk is read, and sync runs. */
    private val work: CoroutineContext = Dispatchers.IO,
) : DeviceNotes {
    private class Opened(val store: LocalNoteDatabase, val engine: SyncEngine, val runs: Job, val conflicts: NoteConflicts) {
        suspend fun close() {
            engine.stop()
            // A stopped run may still write down an answer.
            runs.children.toList().joinAll()
            store.close()
        }
    }

    /** The app's one answer to whether the database has the migrations this build needs. */
    private val gate = SchemaGate()
    private val pause = SyncPause()
    private val opening = Mutex()

    @Volatile
    private var opened: Opened? = null

    /** The server has ended the session. The library's own read finds that out too, and leaves. */
    var onSessionEnded: () -> Unit = {}

    init {
        // Never closed: this lives as long as the session.
        keys.observeBeforeClear(::flush)
    }

    override fun holds(userId: LowercaseUuid) = EditingPermission.allowsEditing(userId, testAccount)

    private suspend fun opened(userId: LowercaseUuid): Opened = opening.withLock {
        opened?.let {
            if (it.store.userId == userId) return it
            opened = null
            it.close()
        }
        val servers = checkNotNull(servers(userId))
        val store = LocalNoteDatabase.open(context, userId, testAccount, gate)
        val runs = SupervisorJob()
        val engine = SyncEngine(store, servers.pull, servers.write, CoroutineScope(work + runs), pause, isOnline)
        Opened(store, engine, runs, StoredConflicts(store, engine, ::held)).also { opened = it }
    }

    override suspend fun notes(userId: LowercaseUuid): PulledRows = withContext(work) { opened(userId).store.libraryRows() }

    override suspend fun hasAll(userId: LowercaseUuid): Boolean = withContext(work) { opened(userId).store.hasWholeLibrary() }

    override fun note(id: LowercaseUuid): PulledRows = checkNotNull(opened).store.libraryRows(id)

    override suspend fun sync(userId: LowercaseUuid): LibraryFailure? {
        val opened = withContext(work) { opened(userId) }
        checkSchema()
        val result = try {
            opened.engine.fullSync()
        } catch (refused: LocalStoreException) {
            if (refused.reason == LocalStoreException.Reason.DATABASE_BEHIND) return LibraryFailure.DATABASE_BEHIND
            throw refused
        }
        storeChanged()
        if (result.sessionEnded) throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED)
        val pull = result.pull ?: return LibraryFailure.OFFLINE
        return when {
            pull.refused -> LibraryFailure.UNSAFE_DATA
            pull.errors.any { it.noAnswer } -> LibraryFailure.OFFLINE
            pull.errors.isNotEmpty() -> LibraryFailure.SERVER
            else -> null
        }
    }

    /** Asks until the answer is a definite yes. Only that ends a definite no: a read that fails proves nothing. */
    private suspend fun checkSchema() {
        if (gate.compatibility is SchemaCompatibility.Ok) return
        val answer = SchemaGuard.classify(schema.read())
        if (answer != SchemaCompatibility.Unknown) gate.compatibility = answer
    }

    // Sending

    private var sending: Job? = null
    private var isWaiting = false

    /** Sends what waits, now or right after the send that is on its way. A change that fails waits for the next call. */
    private fun send() {
        val opened = opened ?: return
        isWaiting = true
        if (sending?.isActive == true) return
        sending = scope.launch {
            while (isWaiting) {
                isWaiting = false
                val result = try {
                    opened.engine.drain().also { storeChanged() }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    // The store takes no writes, or the disk failed. The changes are still queued.
                    return@launch
                }
                if (result.sessionEnded) return@launch onSessionEnded()
            }
        }
    }

    // The open note

    private class Shown(val open: OpenNote, val file: OpenNoteFile)

    private var shown: Shown? = null

    /** Goes up when the open note has to be read again: its screen calls [read]. */
    var readings by mutableIntStateOf(0)
        private set

    /** A new note, until it is stored. */
    private var fresh: NoteForEditing? = null

    /** The words of the open note that no save could store, once their screen is gone. */
    private var kept: KeptWords? = null
    private val keptFile get() = keys.userId?.let { KeptWordsFile(context, it) }

    /** The keys at the time of a save. */
    fun held(): HeldKeys? = keys.held

    /** The id of a new, empty note, to open with [com.yidhan.core.library.Library.openNew]. Null when the vault is locked. */
    fun newNote(): LowercaseUuid? = keys.userId?.let { user -> NoteForEditing.new(user).also { fresh = it }.noteId }

    private var hasOfferedKept = false

    /** The note whose words were not stored when the vault last locked, to open again. Null when there is none, and after the first call of an unlock. */
    suspend fun keptNote(): LowercaseUuid? {
        val (held, file) = (keys.held ?: return null) to (keptFile ?: return null)
        if (hasOfferedKept) return null
        hasOfferedKept = true
        val found = withContext(work) { file.read(held) }
        if (keys.keys !== held.keys || kept != null || shown != null) return null
        kept = found
        return found?.noteId
    }

    /** Reads a note for its screen. Null when the vault has locked. Then the screen goes anyway. */
    suspend fun read(id: LowercaseUuid): NoteView? {
        val held = keys.held ?: return null
        val words = kept?.takeIf { it.noteId == id }
        val fresh = fresh?.takeIf { it.noteId == id }
        val view = try {
            withContext(work) {
                val opened = opened(held.userId)
                view(opened, id, opened.store.note(id), held, words, fresh)
            }
        } catch (_: KeyWipedException) {
            null
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            NoteView.Unreadable
        }
        return view.takeIf { keys.keys === held.keys }
    }

    private fun view(opened: Opened, id: LowercaseUuid, row: StoredNoteRow?, held: HeldKeys, words: KeptWords?, fresh: NoteForEditing?): NoteView {
        val store = opened.store
        val opening = row?.let { NoteForEditing.open(it.fields, id, held) }
        // Its ciphertext is never written over, whatever else is waiting.
        if (opening == NoteForEditing.Opening.Locked) return NoteView.Gone
        val stored = (opening as? NoteForEditing.Opening.Editable)?.note
        fun editor(note: NoteForEditing, basedOn: String?) = NoteView.Editor(note, OpenNoteFile(store, basedOn) { saved(id) }, words)
        // Kept words go back on screen whatever has become of their note. Their save finds the conflict, or says why it cannot.
        if (words != null) return editor(stored ?: fresh ?: NoteForEditing.new(held.userId, id), words.basedOn)
        val standing = store.standing(id, basedOn = row?.contentHash)
        return when {
            standing == NoteStanding.InConflict -> {
                // Opening the note takes back a "Not now", until the next one.
                if (!gate.blocksWrites) store.offerConflicts(id)
                NoteView.InConflict(opened.conflicts)
            }
            standing == NoteStanding.InTrash || (row == null && fresh == null) -> NoteView.Gone
            gate.blocksWrites -> NoteView.EditingOff
            opening is NoteForEditing.Opening.ReadOnly -> NoteView.ReadOnly(opening.reason)
            else -> editor(stored ?: fresh!!, row?.contentHash)
        }
    }

    /**
     * The reader asks for a refresh: [load] is it. The conflicts put off with "Not now" are offered
     * again, which no other sync may do. Returns the note whose conflict should open now, or null.
     */
    suspend fun refresh(load: suspend () -> Unit): LowercaseUuid? {
        val store = opened?.store
        // The refresh goes on without this: a database that is behind takes no writes.
        suspend fun <R> orNull(body: (LocalNoteDatabase) -> R): R? = try {
            store?.let { withContext(work) { body(it) } }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            null
        }
        orNull { it.offerConflicts() }
        load()
        return orNull { it.openConflicts().firstOrNull() }?.takeIf { shown == null && keys.held != null }
    }

    /** The reader has settled the open note's conflict. Its screen reads it again, and the choice is sent. */
    fun conflictSettled() {
        readings++
        send()
    }

    /** [open] is on screen. Every call goes with one of [left] or [removed]. */
    fun showing(open: OpenNote, view: NoteView.Editor) {
        shown = Shown(open, view.file)
        view.kept?.let { open.restore(it.text) }
        // The note may have changed since it was read.
        storeChanged()
    }

    /** The reader has left the note, with its words saved or given up. */
    fun left(open: OpenNote) {
        if (shown?.open !== open) return
        shown = null
        open.saver.close()
        fresh = null
        forgetKept(open.saver.note.noteId)
    }

    /** The screen is gone and the reader has not left: the phone changed its theme, say. Words no save could store wait for the next one. */
    fun removed(open: OpenNote) {
        val shown = shown?.takeIf { it.open === open } ?: return
        this.shown = null
        if (!open.saver.close()) keep(shown)
    }

    /**
     * Saves the words on screen now: before the app goes to the background, and before a lock wipes
     * the keys. What cannot be saved goes to a file of its own, encrypted: the app may be ended next.
     */
    fun flush() {
        val shown = shown ?: return
        if (shown.open.saver.flush()) return
        keep(shown)
        val (words, held) = (kept ?: return) to (keys.held ?: return)
        keptFile?.write(words, held)
    }

    private fun keep(shown: Shown) {
        if (keys.held == null) return
        val words = shown.open.saver.unsavedWords() ?: return
        kept = KeptWords(shown.open.saver.note.noteId, words, shown.file.basedOn)
    }

    private fun forgetKept(id: LowercaseUuid) {
        if (kept?.noteId != id) return
        kept = null
        keptFile?.delete()
    }

    private fun saved(id: LowercaseUuid) {
        forgetKept(id)
        shown?.open?.isConfirmed = false
        send()
    }

    /** After a sync or a send: the open note may have a newer version, be in conflict, or be gone. */
    private fun storeChanged() {
        val (store, held) = (opened?.store ?: return) to (keys.held ?: return)
        val shown = shown
        // A note in the reader is read again: it may be one the editor can open now, or be gone.
        if (shown == null) {
            readings++
            return
        }
        val saver = shown.open.saver
        // No row yet.
        if (shown.file.basedOn == null) return
        val standing = store.standing(saver.note.noteId, shown.file.basedOn)
        shown.open.isConfirmed = standing == NoteStanding.Current(isConfirmed = true)
        when (standing) {
            is NoteStanding.Current -> shown.open.isInTrash = false
            is NoteStanding.Newer -> {
                val newer = NoteForEditing.open(standing.row.fields, saver.note.noteId, held)
                if (newer is NoteForEditing.Opening.Editable) {
                    if (shown.open.adopt(newer.note)) {
                        shown.file.basedOn = standing.row.contentHash
                        storeChanged()
                    }
                } else if (!saver.hasUnsavedWords()) {
                    readings++
                }
            }
            // The last words go into this device's side of it.
            NoteStanding.InConflict -> if (saver.flush()) readings++
            // Words being written keep the note open for the rest of the visit. The next save puts a deleted one in conflict.
            NoteStanding.InTrash -> when {
                shown.open.isInTrash -> Unit
                saver.hasUnsavedWords() -> shown.open.isInTrash = true
                else -> readings++
            }
            NoteStanding.Gone -> if (!saver.hasUnsavedWords()) readings++
        }
    }

    override fun cleared() {
        opened?.engine?.stop()
        sending?.cancel()
        sending = null
        isWaiting = false
        shown?.open?.let {
            it.saver.close()
            it.wipe()
        }
        shown = null
        fresh = null
        kept = null
        hasOfferedKept = false
    }
}
