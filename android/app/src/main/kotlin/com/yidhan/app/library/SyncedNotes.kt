package com.yidhan.app.library

import android.content.Context
import android.os.SystemClock
import android.view.View
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.yidhan.app.conflict.NoteConflicts
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.editor.WritingPlace
import com.yidhan.app.editor.goTo
import com.yidhan.app.editor.isKeyboardOpen
import com.yidhan.app.editor.writingPlace
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.letters.LetterRefusal
import com.yidhan.core.letters.LetterSheet
import com.yidhan.core.letters.LetterSourceRead
import com.yidhan.core.library.DeviceNotes
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.notehtml.ReadOnlyReason
import com.yidhan.core.session.AccountData
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.session.UnsentWork
import com.yidhan.core.session.VaultKeyHolder
import com.yidhan.core.store.EditingPermission
import com.yidhan.core.store.KeptWords
import com.yidhan.core.store.NoteForEditing
import com.yidhan.core.store.NoteWrite
import com.yidhan.core.store.NoteWriteStore
import com.yidhan.core.store.StarterNotes
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.ClientVersionGuard
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.ClientVersionReader
import com.yidhan.core.sync.ClientVersionStatus
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGuard
import com.yidhan.core.sync.SchemaVersionReader
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.StuckClock
import com.yidhan.core.sync.SyncLine
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.NoteStanding
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.addStarterNotes
import com.yidhan.store.fields
import com.yidhan.store.letterSource
import com.yidhan.store.libraryRows
import com.yidhan.store.saveOver
import com.yidhan.store.standing
import com.yidhan.store.sync.DrainResult
import com.yidhan.store.sync.FullSyncResult
import com.yidhan.store.sync.LiveUpdate
import com.yidhan.store.sync.LiveUpdates
import com.yidhan.store.sync.PullResult
import com.yidhan.store.sync.hasWholeLibrary
import com.yidhan.store.sync.isRefused
import com.yidhan.store.sync.offerConflicts
import com.yidhan.store.sync.openConflicts
import com.yidhan.store.sync.queueCounts
import com.yidhan.store.tagRows
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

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
    /** That version's content hash. Null for a note that is not stored yet, which has nothing to pin or tag. */
    basedOn: String?,
    private val onSaved: () -> Unit,
) : NoteWriteStore {
    override val userId get() = store.userId

    var basedOn by mutableStateOf(basedOn)
        internal set

    /**
     * The content hash of the words the server has confirmed for this note, while nothing of it waits
     * here. Null when that is not known.
     */
    internal var confirmed by mutableStateOf<String?>(null)

    override fun apply(write: NoteWrite) {
        store.saveOver(write, basedOn)
        basedOn = write.encrypted.contentHash
        // Also when these are the confirmed words again: the server may be taking others just now.
        confirmed = null
        onSaved()
    }
}

/** Asks Android to run [SyncedNotes.sendInBackground], also when the app has been ended by then. */
interface BackgroundSends {
    /** In place of one asked for before. It runs once there is a network. */
    fun schedule()

    fun cancel()
}

/**
 * The notes on this device and their sync, for an account that may edit (`NoteSyncHost.swift`,
 * `NoteSyncSession.swift`). Nothing is opened for any other account.
 *
 * What syncs, and when:
 * - After an unlock and on a manual refresh, all of it ([sync]), with the changes that were blocked.
 * - After each save, what waits. A change that fails goes again when its delay is over.
 * - While the vault is open, the app in front and the phone online: each change as it comes live, and
 *   all of it every minute and on each return to that state ([LiveUpdates]).
 * - In the background and while locked, only what waits, which needs no key ([sendInBackground]).
 *
 * [actions] changes the notes for the reader, and [change] is its one way in.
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
    servers: (LowercaseUuid) -> SyncServers?,
    private val schema: SchemaVersionReader,
    private val isOnline: () -> Boolean,
    /** Asked from any thread. */
    isSignedIn: (LowercaseUuid) -> Boolean,
    private val background: BackgroundSends,
    /** Where the disk is read, and sync runs. */
    private val work: CoroutineContext = Dispatchers.IO,
    private val isKeyboardOpen: (View) -> Boolean = View::isKeyboardOpen,
    private val clientVersion: ClientVersionReader = ClientVersionReader { ClientVersionRead.Nothing },
    val clientVersionGate: ClientVersionGate = ClientVersionGate(),
) : DeviceNotes, AccountData {
    private val stores = NoteStores(context, testAccount, servers, isSignedIn, isOnline, ::held, work, clientVersionGate)
    private val gate get() = stores.gate

    /** Non-null when this build is confirmed older than `min_android_version`. */
    var clientOutdated by mutableStateOf(clientVersionGate.outdated)
        private set

    /** True while a manual "Check again" of `min_android_version` is running. */
    var isCheckingClientVersion by mutableStateOf(false)
        private set

    /** Shows these notes. It hears of every change that it did not ask for. */
    var library: Library? = null

    /** What the reader does to a note besides writing in it: pin, tags and trash. */
    val actions = NoteActions(this, scope, work)

    init {
        // Never closed: this lives as long as the session.
        keys.observeBeforeClear(::flush)
        scope.launch { stores.finishDeletions() }
        scope.launch {
            clientVersionGate.state.drop(1).collect { status ->
                clientOutdated = status as? ClientVersionStatus.ClientOutdated
                updateLine()
            }
        }
    }

    override fun holds(userId: LowercaseUuid) = EditingPermission.allowsEditing(userId, testAccount)

    override suspend fun notes(userId: LowercaseUuid): PulledRows = withContext(work) {
        stores.open(userId).store.also(::addStarterNotes).libraryRows()
    }

    override suspend fun hasAll(userId: LowercaseUuid): Boolean = withContext(work) { stores.open(userId).store.hasWholeLibrary() }

    override suspend fun isRefused(userId: LowercaseUuid): Boolean = withContext(work) { stores.open(userId).store.isRefused() }

    override fun note(id: LowercaseUuid): PulledRows = checkNotNull(stores.current).store.libraryRows(id)

    override fun tags(): List<ServerTagRow> = checkNotNull(stores.current).store.tagRows()

    override suspend fun sync(userId: LowercaseUuid): LibraryFailure? {
        val opened = stores.open(userId)
        checkSchema()
        refreshClientVersion()
        updateLine()
        val result = try {
            if (retriesBlocked && !clientVersionGate.blocksSends) {
                opened.engine.retryBlocked()
                retriesBlocked = false
            }
            opened.engine.fullSync()
        } catch (refused: LocalStoreException) {
            if (refused.reason == LocalStoreException.Reason.DATABASE_BEHIND) return LibraryFailure.DATABASE_BEHIND
            throw refused
        }
        storeChanged()
        if (result.sessionEnded) throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED)
        retryLater(result.push)
        openConflict()
        hasSynced = true
        follow(syncsFirst = false)
        return failure(result)
    }

    private fun failure(result: FullSyncResult): LibraryFailure? {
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

    /**
     * Reads `schema_version.min_android_version` in a separate fail-open request.
     * Never caches `Ok` forever; retains a confirmed outdated floor across offline drops.
     */
    suspend fun refreshClientVersion(): ClientVersionStatus {
        val read = if (!isOnline()) ClientVersionRead.Offline else clientVersion.read()
        val status = clientVersionGate.apply(read)
        clientOutdated = clientVersionGate.outdated
        updateLine()
        return status
    }

    /** Manual "Check again" from the update banner. Resumes syncing if the floor was lowered. */
    fun checkClientVersionAndResume() {
        if (isCheckingClientVersion) return
        scope.launch {
            isCheckingClientVersion = true
            try {
                val status = refreshClientVersion()
                if (!ClientVersionGuard.blocksSends(status) && !clientVersionGate.blocksSends) {
                    send()
                }
            } finally {
                isCheckingClientVersion = false
            }
        }
    }

    // Setup

    /** The keys of an account that was set up here, until its first notes are read. */
    @Volatile
    private var newAccount: HeldKeys? = null

    override fun accountSetUp() {
        newAccount = keys.held
    }

    private fun addStarterNotes(store: LocalNoteDatabase) {
        val held = newAccount?.takeIf { it.userId == store.userId } ?: return
        newAccount = null
        try {
            store.addStarterNotes(StarterNotes.prepare(held, System.currentTimeMillis()))
        } catch (_: Exception) {
            // The account works without them.
        }
    }

    // Syncs that nobody asks for

    private var isInFront = false

    /** The library has had its sync of this unlock. */
    private var hasSynced = false
    private var following: Job? = null
    private var retry: Job? = null

    /** The app is in front. */
    fun enterFront() {
        isInFront = true
        follow()
    }

    /** The app has left the front. The open note's screen has saved it by now. */
    fun leaveFront() {
        isInFront = false
        stopSyncs()
        sendLater()
    }

    fun connectionChanged(isOnline: Boolean) {
        if (isOnline) follow() else stopSyncs()
        updateLine()
    }

    /** Follows the server's changes when all allows it. [syncsFirst]: with a sync before the stream is there. */
    private fun follow(syncsFirst: Boolean = true) {
        val userId = keys.userId
        if (userId == null || !isInFront || !hasSynced || !isOnline() || following?.isActive == true) return
        following = scope.launch {
            try {
                val opened = stores.open(userId)
                checkSchema()
                refreshClientVersion()
                coroutineScope {
                    if (syncsFirst) launch { updated(LiveUpdate.Synced(opened.engine.fullSync())) }
                    opened.live.run(::updated)
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: SessionEndedException) {
                sessionEnded()
            } catch (_: Exception) {
                // The store takes no writes, or the disk failed. The next return to the front tries again, and so does a refresh.
            }
        }
    }

    private fun stopSyncs() {
        following?.cancel()
        following = null
        retry?.cancel()
        retry = null
        retrying?.cancel()
        stores.current?.engine?.stop()
    }

    private fun updated(update: LiveUpdate) {
        when (update) {
            is LiveUpdate.Stored -> {
                storeChanged()
                library?.deviceChanged()
            }
            is LiveUpdate.Synced -> {
                val result = update.result
                if (result.sessionEnded) return sessionEnded()
                if (result.stopped) return
                storeChanged()
                retryLater(result.push)
                if (result.pull != null) library?.synced(failure(result), hasChanged = result.pull?.hasChanged == true || result.push?.hasChanged == true)
            }
        }
        openConflict()
    }

    private val PullResult.hasChanged get() = pulledNotes + deletedNotes + pulledTags + deletedTags + addedLinks + removedLinks > 0
    private val DrainResult.hasChanged get() = processed + conflicts > 0

    /** The server has ended the session. The library's own read finds that out too, and leaves. */
    private fun sessionEnded() {
        library?.load()
    }

    /** Sends again once the first delay of a failed change is over. With no answer there is no delay: that waits for the network. */
    private fun retryLater(push: DrainResult?) {
        retry?.cancel()
        retry = null
        val at = push?.takeUnless { it.stopped || it.sessionEnded }?.nextAttemptAt ?: return
        if (!isInFront || keys.held == null) return
        retry = scope.launch {
            // It can be over already, when another change took long.
            delay((at - System.currentTimeMillis()).coerceAtLeast(SOONEST_RETRY_MILLIS))
            retry = null
            send()
        }
    }

    /** Leaves what waits to [sendInBackground]. */
    private fun sendLater() {
        val store = stores.current?.store ?: return
        val isWaiting = try {
            store.queueCounts().pending > 0
        } catch (_: Exception) {
            true
        }
        if (isWaiting) background.schedule()
    }

    /**
     * Sends what waits of [userId], who is signed in. It needs no key, so the vault can be locked and
     * the app just started for this. False when some of it still waits, for another try later.
     */
    suspend fun sendInBackground(userId: LowercaseUuid): Boolean {
        if (!holds(userId)) return true
        try {
            val opened = stores.openExisting(userId) ?: return true
            suspend fun isDone() = withContext(work) { opened.store.queueCounts().pending } == 0L
            if (isDone()) return true
            checkSchema()
            val versionStatus = refreshClientVersion()
            if (ClientVersionGuard.blocksSends(versionStatus) || clientVersionGate.blocksSends) return true
            val result = opened.engine.drain()
            storeChanged()
            // Nothing more goes until the reader has signed in.
            return result.sessionEnded || isDone()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (refused: LocalStoreException) {
            // Signed out meanwhile.
            return refused.reason == LocalStoreException.Reason.WRONG_USER
        } catch (_: Exception) {
            return false
        }
    }

    // Changes that do not get through

    /** What the library says about them, and the open note when some are blocked. */
    var syncLine by mutableStateOf<SyncLine>(SyncLine.Hidden)
        private set
    private var stuck = StuckClock()
    private var stuckCheck: Job? = null

    /**
     * The next [sync] of the library lets the blocked changes wait again: the first of an unlock, and
     * one the reader asks for. No other does, or a server that refuses for good would be asked for ever.
     */
    private var retriesBlocked = true
    private var retrying: Job? = null

    /** The line when the reader chose Retry. The changes wait again at once, and the line would go before one has arrived. */
    private var retryingFrom: SyncLine.Blocked? = null

    /** "Retry blocked changes" (`retryBlockedChanges`): they wait again, and what waits is sent. Nothing unless [syncLine] offers it, so a second tap does nothing. */
    fun retryBlocked() {
        val opened = stores.current ?: return
        val from = (syncLine as? SyncLine.Blocked)?.takeIf { it.retry == SyncLine.Retry.AVAILABLE } ?: return
        retryingFrom = from
        updateLine()
        retrying = scope.launch {
            try {
                val versionStatus = refreshClientVersion()
                if (ClientVersionGuard.blocksSends(versionStatus) || clientVersionGate.blocksSends) return@launch
                if (opened.engine.retryBlocked() > 0) {
                    send()
                    sending?.join()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // The store takes no writes, or the disk failed. They are still blocked, and the line says so.
            } finally {
                if (retryingFrom === from) {
                    retryingFrom = null
                    updateLine()
                }
            }
        }
    }

    private fun updateLine() {
        stuckCheck?.cancel()
        stuckCheck = null
        val store = openStore
        if (store == null || keys.held == null) return hideLine()
        val counts = try {
            store.queueCounts()
        } catch (_: Exception) {
            return
        }
        val now = SystemClock.elapsedRealtime()
        val isStuck = stuck.isStuck(counts.pending, now)
        stuck.stuckAt?.takeIf { !isStuck }?.let { at ->
            stuckCheck = scope.launch {
                delay(at - now)
                stuckCheck = null
                updateLine()
            }
        }
        syncLine = retryingFrom?.takeIf { counts.blocked < it.count }?.copy(retry = SyncLine.Retry.RUNNING)
            ?: SyncLine.of(
                counts.pending, counts.blocked, counts.blockedError,
                isOnline(), isStuck, retryingFrom != null, gate.blocksWrites, clientVersionGate.blocksSends,
            )
    }

    private fun hideLine() {
        stuckCheck?.cancel()
        stuckCheck = null
        stuck = StuckClock()
        syncLine = SyncLine.Hidden
    }

    // Conflicts

    /** Opens the conflict of the note [id], also after a "Not now". False when the library is not there to show it. */
    internal fun askAbout(id: LowercaseUuid): Boolean {
        val library = library?.takeIf { it.state.value is LibraryState.Loaded } ?: return false
        library.openAny(id)
        return true
    }

    /** Opens the first conflict that waits for an answer, unless a note is open. One put off with "Not now" does not. */
    private fun openConflict() {
        val library = library ?: return
        val shows = library.state.value as? LibraryState.Loaded ?: return
        if (shows.open != null || shown != null || keys.held == null) return
        val conflict = try {
            stores.current?.store?.openConflicts()?.firstOrNull()
        } catch (_: Exception) {
            null
        }
        if (conflict != null) library.openAny(conflict)
    }

    // Sign-out

    override suspend fun unsentWork(userId: LowercaseUuid): UnsentWork {
        flush()
        return stores.unsent(userId, kept?.noteId)
    }

    override suspend fun delete(userId: LowercaseUuid, evenUnsent: Boolean) {
        // Nobody is signed in to send it.
        background.cancel()
        try {
            if (stores.delete(userId, evenUnsent) && lostWordsOf == userId) lostWordsOf = null
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // The next launch goes on with it.
        }
    }

    // What the reader changes

    /**
     * The one way a pin, a tag or a trash is stored: [body] changes the store and queues the change. The
     * library has it at once, and then it is sent. Whatever [body] throws comes out, with nothing changed.
     * [note] is the note it changes, or null when it changes only tags.
     */
    internal fun <R> change(note: LowercaseUuid?, body: (LocalNoteDatabase) -> R): R {
        val store = stores.current?.store
        // Behind a lock nothing is written, whoever's store is still open.
        if (store == null || store.userId != keys.userId) throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
        val result = body(store)
        changed(note)
        return result
    }

    /**
     * As [change], for a change of many rows, which would hold up the main thread. [body] runs where the
     * disk is read. Make it one transaction: a lock can come while it runs. A sign-out waits for it, and
     * counts what it left to send.
     *
     * Neither a lock nor a cancelled caller stops it, or keeps [onDone] from being told what it wrote. A
     * [body] that should then write nothing has to throw.
     */
    internal suspend fun <R> changeMany(body: (LocalNoteDatabase) -> R, onDone: (R) -> Unit = {}): R {
        val store = openStore ?: throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
        return withContext(NonCancellable) {
            val result = stores.use(store, body)
            onDone(result)
            // Behind a lock it is left to the background, as the lock did with what waited then.
            if (openStore === store) changed(note = null) else sendLater()
            result
        }
    }

    private fun changed(note: LowercaseUuid?) {
        storeChanged()
        library?.changedHere(note)
        send()
    }

    /** The store of the account whose vault is open, for reading. */
    internal val openStore get() = stores.current?.store?.takeIf { it.userId == keys.userId }

    /**
     * Saves the note [id] if it is open in the editor. False when that failed, and then its screen
     * holds words that are nowhere else and says so.
     */
    internal fun saveOpen(id: LowercaseUuid): Boolean = screens.filter { it.open.saver.note.noteId == id }.all { it.open.saver.flush() }

    /** The reader has put the note [id] in the trash, so its screen goes. */
    internal fun closeTrashed(id: LowercaseUuid) {
        screens.map { it.open }.filter { it.saver.note.noteId == id }.forEach(::left)
        val library = library ?: return
        if ((library.state.value as? LibraryState.Loaded)?.open?.id == id) library.close()
    }

    // Sending

    private var sending: Job? = null
    private var isWaiting = false

    /** Sends what waits, now or right after the send that is on its way. */
    private fun send() {
        val opened = stores.current ?: return
        isWaiting = true
        if (sending?.isActive == true) return
        sending = scope.launch {
            while (isWaiting) {
                isWaiting = false
                val versionStatus = refreshClientVersion()
                if (ClientVersionGuard.blocksSends(versionStatus) || clientVersionGate.blocksSends) return@launch
                val result = try {
                    opened.engine.drain()
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    // The store takes no writes, or the disk failed. The changes are still queued.
                    return@launch
                }
                storeChanged()
                if (result.sessionEnded) return@launch sessionEnded()
                retryLater(result)
                // A note's screen has the list read that note when it closes.
                if (shown == null && result.hasChanged) library?.deviceChanged()
                openConflict()
            }
        }
    }

    // The open note

    private class Shown(val open: OpenNote, val file: OpenNoteFile)

    /**
     * Every note screen there is. Android can put the app on top of itself, in another activity, and then
     * there are two for one note. Each one's words are saved and wiped.
     */
    private val screens = mutableStateListOf<Shown>()

    /** The one that follows its note: the last that said [showing]. */
    private var shown by mutableStateOf<Shown?>(null)

    /**
     * Where the reader was in the open note when its screen stopped, for the next screen if Android makes
     * the activity again. Only in memory, and without words: never in the activity's saved state, which can
     * reach the disk. [basedOn] is the version it is a place in. [at] is null when no field had the caret.
     */
    private class Place(val noteId: LowercaseUuid, val basedOn: String?, val at: WritingPlace?)

    private var place: Place? = null

    /** Goes up when the open note has to be read again: its screen calls [read]. */
    var readings by mutableIntStateOf(0)
        private set

    /** A new note, until it is stored. */
    private var fresh: NoteForEditing? = null

    /** The words of the open note that no save could store, once their screen is gone. */
    private var kept: KeptWords? = null

    /** Whose [kept] the disk did not take either. */
    private var keptNowhere: LowercaseUuid? = null
    private var lostWordsOf by mutableStateOf<LowercaseUuid?>(null)

    /** The last lock lost words of this user: no save could store them, and the disk had no room for the file. */
    val hasLostWords get() = lostWordsOf.let { it != null && it == keys.userId }

    fun dismissLostWords() {
        lostWordsOf = null
    }

    private val keptFile get() = keys.userId?.let { KeptWordsFile(context, it) }

    /** The keys at the time of a save. */
    fun held(): HeldKeys? = keys.held

    /** The id of a new, empty note, to open with [com.yidhan.core.library.Library.openNew]. Null when the vault is locked. */
    fun newNote(): LowercaseUuid? = keys.userId?.let { user -> NoteForEditing.new(user).also { fresh = it }.noteId }

    private var hasOffered = false

    /**
     * The note to open by itself after an unlock: the one whose words were not stored when the vault
     * last locked, or else the first in conflict, also after a "Not now". Null when there is none, and
     * after the first call of an unlock.
     */
    suspend fun noteToOpen(): LowercaseUuid? {
        val (held, file) = (keys.held ?: return null) to (keptFile ?: return null)
        if (hasOffered) return null
        hasOffered = true
        val found = withContext(work) { file.read(held) }
        val conflict = orNull { store ->
            store.offerConflicts()
            store.openConflicts().firstOrNull()
        }
        if (keys.keys !== held.keys || kept != null || shown != null) return null
        kept = found
        return found?.noteId ?: conflict
    }

    /** Null when there is no store, or it does not answer. */
    private suspend fun <R> orNull(body: (LocalNoteDatabase) -> R): R? = try {
        stores.current?.store?.let { withContext(work) { body(it) } }
    } catch (cancelled: CancellationException) {
        throw cancelled
    } catch (_: Exception) {
        null
    }

    /**
     * Reads a note for its screen. Null when the vault has locked. Then the screen goes anyway.
     * [isOpening]: the reader has just opened it, and this is not a sync that has it read again.
     */
    suspend fun read(id: LowercaseUuid, isOpening: Boolean = true): NoteView? {
        val held = keys.held ?: return null
        val words = kept?.takeIf { it.noteId == id }
        val fresh = fresh?.takeIf { it.noteId == id }
        val view = try {
            withContext(work) {
                val opened = stores.open(held.userId)
                view(opened, id, opened.store.note(id), held, words, fresh, isOpening)
            }
        } catch (_: KeyWipedException) {
            null
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            NoteView.Unreadable
        }
        // The choice between two versions, say, comes first. There is no place to go back to after it.
        if (view !is NoteView.Editor) place = null
        return view.takeIf { keys.keys === held.keys }
    }

    private fun view(
        opened: NoteStores.Opened,
        id: LowercaseUuid,
        row: StoredNoteRow?,
        held: HeldKeys,
        words: KeptWords?,
        fresh: NoteForEditing?,
        isOpening: Boolean,
    ): NoteView {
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
                // Opening the note takes back a "Not now", until the next one. A sync does not.
                if (isOpening && !gate.blocksWrites) store.offerConflicts(id)
                NoteView.InConflict(opened.conflicts)
            }
            standing == NoteStanding.InTrash || (row == null && fresh == null) -> NoteView.Gone
            gate.blocksWrites -> NoteView.EditingOff
            opening is NoteForEditing.Opening.ReadOnly -> NoteView.ReadOnly(opening.reason)
            else -> editor(stored ?: fresh!!, row?.contentHash)
        }
    }

    /**
     * The reader asks for a refresh. The conflicts put off with "Not now" are offered
     * again, which no other sync may do.
     */
    suspend fun refresh() {
        // The refresh goes on without this: a database that is behind takes no writes.
        orNull { it.offerConflicts() }
        retriesBlocked = true
        library?.load()?.join()
    }

    /** The reader has settled the open note's conflict. Its screen reads it again, and the choice is sent. */
    fun conflictSettled() {
        readings++
        send()
    }

    /** [open] is on screen. Every call goes with one of [left] or [removed]. */
    fun showing(open: OpenNote, view: NoteView.Editor) {
        shown = Shown(open, view.file).also(screens::add)
        view.kept?.let { open.restore(it.text) }
        // The note may have changed since it was read.
        storeChanged()
    }

    /**
     * Puts the caret, the selection and the keyboard back where they were before Android made the activity
     * again. False when it did not, or when the note has another version by now. Once only.
     */
    internal fun returnTo(open: OpenNote): Boolean {
        val place = place ?: return false
        this.place = null
        val shown = shown?.takeIf { it.open === open } ?: return false
        if (place.noteId != open.saver.note.noteId || place.basedOn != shown.file.basedOn) return false
        place.at?.let(open::goTo)
        return true
    }

    /** The note has been closed. */
    internal fun forgetPlace() {
        place = null
    }

    /** Whether [view]'s editor is on screen. */
    internal fun isShowing(view: NoteView?) = view is NoteView.Editor && shown?.file === view.file

    /** The reader has left the note, with its words saved or given up. */
    fun left(open: OpenNote) {
        take(open) ?: return
        open.saver.close()
        fresh = null
        forgetKept(open.saver.note.noteId)
    }

    /**
     * The screen is gone and the reader has not left. Words no save could store wait for the next one.
     * [isRemade]: Android makes the activity again, and the next screen goes on where this one was.
     */
    fun removed(open: OpenNote, isRemade: Boolean = false) {
        val screen = take(open) ?: return
        if (!isRemade) place = null
        if (!open.saver.close()) keep(screen)
    }

    /** Takes the screen of [open] off the list. Null when it is not there. */
    private fun take(open: OpenNote): Shown? {
        val screen = screens.find { it.open === open } ?: return null
        screens -= screen
        if (shown === screen) shown = null
        return screen
    }

    /**
     * What the line over [open] says. It compares the words on screen with those the server has
     * confirmed, so nothing that is missed can leave "Synced" over other words.
     */
    internal fun status(open: OpenNote): String? {
        val file = screens.find { it.open === open }?.file ?: return null
        val state = open.saver.state.value
        // The banner says it.
        if (open.failure(state) != null) return null
        return NoteSaveCopy.status(state, onScreen = file.basedOn.takeIf { open.saver.isSaved }, file.confirmed)
    }

    /**
     * Saves the words on screen now: before the app goes to the background, and before a lock wipes
     * the keys. What cannot be saved goes to a file of its own, encrypted: the app may be ended next.
     */
    fun flush() = screens.toList().forEach(::flush)

    private fun flush(shown: Shown) {
        if (shown.open.saver.flush()) return
        keep(shown)
        val (words, held) = (kept ?: return) to (keys.held ?: return)
        keptNowhere = held.userId.takeIf { keptFile?.write(words, held) != true }
    }

    /**
     * The screen of [open] is not in front any more: saves it, and asks for the background send at
     * once. [leaveFront] comes 700 milliseconds later, and the app can be ended before that.
     *
     * The caret is read here: by the time the screen is removed, its fields are off it. [isRemade] as for
     * [removed]. Only then does an open keyboard count, and not when the reader left the app with it.
     */
    fun screenStopped(open: OpenNote, isRemade: Boolean = false) {
        val screen = screens.find { it.open === open }
        screen?.let(::flush)
        // After the save, which makes a version of its own.
        place = screen?.let { Place(it.open.saver.note.noteId, it.file.basedOn, it.open.writingPlace { field -> isRemade && isKeyboardOpen(field) }) }
        sendLater()
    }

    private fun keep(shown: Shown) {
        if (keys.held == null) return
        val words = shown.open.saver.unsavedWords() ?: return
        kept = KeptWords(shown.open.saver.note.noteId, words, shown.file.basedOn)
    }

    // The open note as a letter

    /** Not in the reader, as on the iPhone, nor for a note that another device has moved to the trash. */
    val offersLetter get() = shown?.open?.isInTrash == false

    /** "Share as letter" is open. Here and not in its screen: a turn of the phone must not lose a link that is shown once. */
    var letter by mutableStateOf<LetterSheet?>(null)
        private set

    /** Saves the words on screen first. When that fails, the banner that says so is there, and no sheet. */
    fun shareAsLetter() {
        val (shown, opened) = (shown ?: return) to (stores.current ?: return)
        if (!offersLetter || !shown.open.saver.flush()) return
        closeLetter()
        val id = shown.open.saver.note.noteId
        letter = LetterSheet(
            id,
            opened.letters,
            { letterSource(id) },
            keys,
            scope,
            clientVersionGate = clientVersionGate,
            recheckClientVersion = ::refreshClientVersion,
        ).also { it.load() }
    }

    /** Closes [sheet], and not one that has been opened since. */
    fun closeLetter(sheet: LetterSheet? = letter) {
        sheet?.close()
        if (letter === sheet) letter = null
    }

    /** The note as stored, if that is also what the screen shows. */
    private fun letterSource(id: LowercaseUuid): LetterSourceRead {
        val (store, held) = stores.current?.store to keys.held
        if (store == null || held == null) return LetterSourceRead.Refused(LetterRefusal.CLOSED)
        val shown = shown?.takeIf { it.open.saver.note.noteId == id }
        if (shown != null && shown.file.basedOn == null) return LetterSourceRead.Refused(LetterRefusal.EMPTY)
        val read = try {
            store.letterSource(id, held)
        } catch (_: Exception) {
            return LetterSourceRead.Refused(LetterRefusal.CLOSED)
        }
        return when {
            read !is LetterSourceRead.Ready -> read
            shown?.open?.saver?.hasUnsavedWords() == true -> LetterSourceRead.Refused(LetterRefusal.UNSAVED_WORDS)
            shown?.file?.basedOn != read.source.contentHash -> LetterSourceRead.Refused(LetterRefusal.NOT_ON_SCREEN)
            else -> read
        }
    }

    private fun forgetKept(id: LowercaseUuid) {
        if (kept?.noteId != id) return
        kept = null
        keptNowhere = null
        keptFile?.delete()
    }

    private fun saved(id: LowercaseUuid) {
        forgetKept(id)
        send()
    }

    /** After a sync or a send: the open note may have a newer version, be in conflict, or be gone. */
    private fun storeChanged() {
        actions.storeChanged()
        updateLine()
        val (store, held) = (stores.current?.store ?: return) to (keys.held ?: return)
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
        shown.file.confirmed = shown.file.basedOn.takeIf { standing == NoteStanding.Current(isConfirmed = true) }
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
        letter?.noteChanged()
    }

    override fun cleared() {
        closeLetter()
        actions.cleared()
        stopSyncs()
        sendLater()
        hasSynced = false
        retriesBlocked = true
        retryingFrom = null
        hideLine()
        place = null
        newAccount = null
        sending?.cancel()
        sending = null
        isWaiting = false
        for (screen in screens) {
            screen.open.saver.close()
            screen.open.wipe()
        }
        screens.clear()
        shown = null
        fresh = null
        if (kept != null) keptNowhere?.let { lostWordsOf = it }
        kept = null
        keptNowhere = null
        hasOffered = false
    }

    private companion object {
        const val SOONEST_RETRY_MILLIS = 250L
    }
}
