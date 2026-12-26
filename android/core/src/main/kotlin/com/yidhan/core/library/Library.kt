package com.yidhan.core.library

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.PlaintextNoteException
import com.yidhan.core.search.LibrarySearch
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.HeldKeys
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

sealed interface LibraryState {
    /** Nothing loaded: locked, signed out, or not started. */
    data object Idle : LibraryState

    /** The first load is running. */
    data object Loading : LibraryState

    /** The whole library. */
    data class Loaded(
        val notes: List<LibraryNote>,
        val isRefreshing: Boolean = false,
        /** The last refresh failed, and [notes] is the list from before it. */
        val refreshFailure: LibraryFailure? = null,
        /**
         * The note on screen, and never a locked one. It is one of [notes], but for a new note with
         * no words yet, and one that went from this device while it was open.
         */
        val open: LibraryNote? = null,
        /** By name: every tag of an account that may edit, and for any other those its notes have. */
        val tags: List<LibraryTag> = emptyList(),
        /** The tags of the filter, some of [tags], in the order they were chosen. */
        val filter: List<LibraryTag> = emptyList(),
    ) : LibraryState {
        /** The [notes] that have every tag of the [filter]. The list shows these, and the search runs over them. An export takes all of them. */
        val visible: List<LibraryNote> = TagFilter.apply(notes, filter)
    }

    data class Failed(val failure: LibraryFailure) : LibraryState
}

/**
 * The open vault's notes, decrypted, in memory only (`Library.swift`). An account that may edit
 * reads them from this device, filled by a sync after the unlock and on a manual refresh, and tells
 * this of every other change with [deviceChanged] and [synced]. Every other account reads the
 * server, and that way never writes.
 *
 * The notes go in the same call that drops the keys: lock, auto-lock, sign-out and a new
 * unlock. A load still running then is cancelled, and its result is dropped.
 *
 * Not thread-safe, like [AppSession]: [scope] runs on the session's one thread, and every
 * function is called there. Make it before the first unlock.
 */
class Library(
    private val session: AppSession,
    /** Null when the build has no Supabase project. */
    private val puller: NotePuller?,
    private val scope: CoroutineScope,
    /** Where notes are decrypted. */
    private val work: CoroutineContext = Dispatchers.Default,
    /** Null when the build has no Supabase project. */
    private val device: DeviceNotes? = null,
) {
    private val mutableState = MutableStateFlow<LibraryState>(LibraryState.Idle)
    val state: StateFlow<LibraryState> = mutableState.asStateFlow()

    /** Whose notes these are. Null while the vault is locked. */
    val userId: LowercaseUuid? get() = session.keyHolder.userId

    /** Its index and query go in the same call as the notes. */
    val search = LibrarySearch(scope, work)

    private var loading: Job? = null
    private var rereading: Job? = null
    private val whenCleared = mutableListOf<() -> Unit>()

    /** Counts the notes read again by themselves, so a read of them all that began before one is made again. */
    private var refreshes = 0

    init {
        session.keyHolder.onCleared = ::clear
    }

    private fun clear() {
        loading?.cancel()
        loading = null
        rereading?.cancel()
        rereading = null
        search.clear()
        device?.cleared()
        mutableState.value = LibraryState.Idle
        whenCleared.forEach { it() }
    }

    /**
     * Runs [action] in every call that takes the notes away: a lock, a sign-out, a new unlock and
     * a read that failed closed. Whatever holds a copy of the notes drops it there.
     */
    fun onCleared(action: () -> Unit) {
        whenCleared += action
    }

    /** The first load after an unlock. Does nothing once there is one, so turning the phone does not load again. */
    fun start() {
        if (state.value == LibraryState.Idle) load()
    }

    /** Loads or refreshes. A load already running is not started twice. */
    fun load(): Job {
        loading?.takeIf { it.isActive }?.let { return it }
        // This reads them all, and later.
        rereading?.cancel()
        return scope.launch(start = CoroutineStart.LAZY) { pull() }.also {
            loading = it
            it.start()
        }
    }

    /** Opens a note. A locked note never opens. */
    fun open(id: LowercaseUuid) = updateLoaded { loaded -> loaded.copy(open = loaded.readable(id)) }

    /** Opens the note [id], which has no words here yet. Whoever edits it holds them. */
    fun openNew(id: LowercaseUuid) = updateLoaded { it.copy(open = LibraryNote(id, LibraryNote.Opened(NoteText("", "")))) }

    /** Opens the note [id], also when it is not on the list. Its screen reads it, and closes when there is nothing to show. */
    fun openAny(id: LowercaseUuid) {
        val shown = state.value as? LibraryState.Loaded ?: return
        if (shown.notes.any { it.id == id }) open(id) else openNew(id)
    }

    /** Closes the note. The list then has it as it is on this device now, sent or not. */
    fun close() {
        val left = (state.value as? LibraryState.Loaded)?.open ?: return
        updateLoaded { it.copy(open = null) }
        readAgain(left.id)
    }

    private fun LibraryState.Loaded.readable(id: LowercaseUuid) = notes.find { it.id == id && it.opened != null }

    private fun updateLoaded(change: (LibraryState.Loaded) -> LibraryState.Loaded) {
        mutableState.value = change(state.value as? LibraryState.Loaded ?: return)
    }

    /**
     * The reader has changed the note [id] on this device, or only tags when it is null. The list has
     * that at once.
     */
    fun changedHere(id: LowercaseUuid?) = readAgain(id)

    private fun readAgain(id: LowercaseUuid?) {
        val held = session.keyHolder.held ?: return
        val device = device?.takeIf { it.holds(held.userId) } ?: return
        // A read that runs may have begun before the change.
        refreshes++
        val shown = state.value as? LibraryState.Loaded ?: return
        val read = try {
            val rows = if (id == null) PulledRows(emptyList(), device.tags()) else device.note(id)
            Read(LibraryBuilder.build(rows, held.keys, held.userId), LibraryBuilder.tags(rows.tags))
        } catch (_: Exception) {
            // The read of them all says what is wrong.
            load()
            return
        }
        // A tag can have another name now, or be gone.
        fun retagged(note: LibraryNote) = note.copy(tags = read.tags.filter { tag -> note.tags.any { it.id == tag.id } })
        val others = shown.notes.filter { it.id != id }.let { if (read.tags == shown.tags) it else it.map(::retagged) }
        val notes = (others + read.notes).sortedWith(LibraryNote.newestEditFirst)
        show(shown.copy(notes = notes, tags = read.tags, open = shown.open?.let { open -> notes.find { it.id == open.id && it.opened != null } ?: open }))
    }

    /** Adds the tag [id] to the filter, or takes it out. The query stays. */
    fun toggleFilter(id: String) = filter { shown -> shown.filter.filter { it.id != id }.takeIf { it.size < shown.filter.size } ?: (shown.filter + shown.tags.filter { it.id == id }) }

    /** Shows the notes of every tag again. The query stays. */
    fun clearFilter() = filter { emptyList() }

    private fun filter(change: (LibraryState.Loaded) -> List<LibraryTag>) {
        val shown = state.value as? LibraryState.Loaded ?: return
        show(shown.copy(filter = change(shown)))
    }

    /** Notes and tags on this device have changed with no load: another device's change came, or a send was answered. */
    fun deviceChanged() {
        // A read that runs is made again. A load ends with one.
        refreshes++
        if (loading?.isActive == true || rereading?.isActive == true) return
        if (state.value != LibraryState.Loading && state.value !is LibraryState.Loaded) return
        rereading = scope.launch {
            val held = session.keyHolder.held ?: return@launch
            val device = device?.takeIf { it.holds(held.userId) } ?: return@launch
            fun isOpen() = session.keyHolder.keys === held.keys
            try {
                val read = readHere(device, held)
                if (isOpen()) publish(read, isRefreshing = false, (state.value as? LibraryState.Loaded)?.refreshFailure)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                // The load says what is wrong.
                if (isOpen()) load()
            }
        }
    }

    /** A sync this did not ask for has ended, with [failure] or well. [hasChanged]: it stored something. */
    fun synced(failure: LibraryFailure?, hasChanged: Boolean) {
        // The load that runs shares that sync, or has one of its own.
        if (loading?.isActive == true) return deviceChanged()
        val before = state.value
        when {
            before == LibraryState.Idle -> return
            failure == LibraryFailure.UNSAFE_DATA -> {
                rereading?.cancel()
                return fail(failure)
            }
            // Nobody asked for it, so a list that is here stays as it is, and so does what it says.
            failure != null -> Unit
            before is LibraryState.Failed -> mutableState.value = LibraryState.Loading
            else -> updateLoaded { it.copy(refreshFailure = null) }
        }
        if (hasChanged || state.value == LibraryState.Loading) deviceChanged()
    }

    /** The search index is built again only when a note it is over has changed, or the filter. A tag that is gone leaves the filter, which would hide every note. */
    private fun show(changed: LibraryState.Loaded) {
        val loaded = changed.copy(filter = changed.filter.mapNotNull { chosen -> changed.tags.find { it.id == chosen.id } })
        if (loaded.visible != (state.value as? LibraryState.Loaded)?.visible) search.show(loaded.visible)
        mutableState.value = loaded
    }

    private class Read(val notes: List<LibraryNote>, val tags: List<LibraryTag>)

    private suspend fun pull() {
        val held = session.keyHolder.held ?: return
        val device = device?.takeIf { it.holds(held.userId) }
        if (device == null && puller == null) return
        val before = state.value
        if (before is LibraryState.Loaded) updateLoaded { it.copy(isRefreshing = true) } else mutableState.value = LibraryState.Loading
        // A lock can wipe the keys while a read runs. The read then throws, and shows no notes.
        fun isOpen() = session.keyHolder.keys === held.keys
        try {
            if (device != null) return readDevice(device, held, wasUnsafe = before == LibraryState.Failed(LibraryFailure.UNSAFE_DATA) || device.isRefused(held.userId), ::isOpen)
            val notes = withContext(work) { LibraryBuilder.build(puller!!.pull(held.userId), held.keys, held.userId) }
            if (!isOpen()) return
            // Read again here: the reader may have opened or closed a note while this ran.
            val shown = state.value as? LibraryState.Loaded
            val loaded = LibraryState.Loaded(notes, tags = LibraryBuilder.byName(notes.flatMap { it.tags }), filter = shown?.filter.orEmpty())
            show(loaded.copy(open = shown?.open?.let { loaded.readable(it.id) }))
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            // Cancelled by a lock, which cleared the state, while the error was on its way here.
            if (!isOpen()) return
            val failure = failure(error, orElse = if (device == null) LibraryFailure.SERVER else LibraryFailure.DEVICE)
            if (failure == null) session.sessionRefused(held.keys) else fail(failure)
        }
    }

    private suspend fun readHere(device: DeviceNotes, held: HeldKeys): Read {
        while (true) {
            val before = refreshes
            val read = withContext(work) {
                val rows = device.notes(held.userId)
                Read(LibraryBuilder.build(rows, held.keys, held.userId), LibraryBuilder.tags(rows.tags))
            }
            if (before == refreshes) return read
        }
    }

    private fun publish(read: Read, isRefreshing: Boolean, failure: LibraryFailure?) {
        val shown = state.value as? LibraryState.Loaded
        val loaded = LibraryState.Loaded(read.notes, isRefreshing, failure, tags = read.tags, filter = shown?.filter.orEmpty())
        // The open note's screen decides what becomes of it: it may hold words that are not stored.
        show(loaded.copy(open = shown?.open?.let { loaded.readable(it.id) ?: it }))
    }

    /** The notes that are here show at once, and again after the sync. After unsafe data nothing shows until a sync has ended well. */
    private suspend fun readDevice(device: DeviceNotes, held: HeldKeys, wasUnsafe: Boolean, isOpen: () -> Boolean) {
        if (state.value !is LibraryState.Loaded && !wasUnsafe) {
            val read = readHere(device, held)
            val hasAll = read.notes.isNotEmpty() || device.hasAll(held.userId)
            if (!isOpen()) return
            if (hasAll) publish(read, isRefreshing = true, failure = null)
        }
        val failure = device.sync(held.userId)
        if (!isOpen()) return
        if (failure == LibraryFailure.UNSAFE_DATA || (failure != null && wasUnsafe)) return fail(failure)
        val read = readHere(device, held)
        if (!isOpen()) return
        if (failure != null && read.notes.isEmpty() && state.value !is LibraryState.Loaded) fail(failure) else publish(read, isRefreshing = false, failure)
    }

    /** Null when the server has ended the session. */
    private fun failure(error: Exception, orElse: LibraryFailure): LibraryFailure? = when (error) {
        is PlaintextNoteException, is MalformedRowException -> LibraryFailure.UNSAFE_DATA
        is AuthGatewayException -> when (error.reason) {
            AuthGatewayException.Reason.SESSION_REJECTED -> null
            AuthGatewayException.Reason.NETWORK -> LibraryFailure.OFFLINE
            AuthGatewayException.Reason.SERVER -> LibraryFailure.SERVER
        }
        else -> orElse
    }

    private fun fail(failure: LibraryFailure) {
        val shown = state.value
        // Unsafe data fails closed: a list loaded earlier goes too, and its index.
        if (failure == LibraryFailure.UNSAFE_DATA) search.clear()
        mutableState.value = if (shown is LibraryState.Loaded && failure != LibraryFailure.UNSAFE_DATA) {
            shown.copy(isRefreshing = false, refreshFailure = failure)
        } else {
            whenCleared.forEach { it() }
            LibraryState.Failed(failure)
        }
    }
}
