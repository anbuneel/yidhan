package com.yidhan.core.library

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PlaintextNoteException
import com.yidhan.core.search.LibrarySearch
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGatewayException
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
        /** The note in the reader. Always one of [notes], and never a locked one. */
        val open: LibraryNote? = null,
    ) : LibraryState

    data class Failed(val failure: LibraryFailure) : LibraryState
}

/**
 * The open vault's notes, decrypted, in memory only (`Library.swift`). It reads the server and
 * never writes.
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
) {
    private val mutableState = MutableStateFlow<LibraryState>(LibraryState.Idle)
    val state: StateFlow<LibraryState> = mutableState.asStateFlow()

    /** Whose notes these are. Null while the vault is locked. */
    val userId: LowercaseUuid? get() = session.keyHolder.userId

    /** Its index and query go in the same call as the notes. */
    val search = LibrarySearch(scope, work)

    private var loading: Job? = null
    private val whenCleared = mutableListOf<() -> Unit>()

    init {
        session.keyHolder.onCleared = ::clear
    }

    private fun clear() {
        loading?.cancel()
        loading = null
        search.clear()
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
        return scope.launch(start = CoroutineStart.LAZY) { pull() }.also {
            loading = it
            it.start()
        }
    }

    /** Opens a note in the reader. A locked note never opens. */
    fun open(id: LowercaseUuid) = updateLoaded { loaded -> loaded.copy(open = loaded.readable(id)) }

    fun close() = updateLoaded { it.copy(open = null) }

    private fun LibraryState.Loaded.readable(id: LowercaseUuid) = notes.find { it.id == id && it.opened != null }

    private fun updateLoaded(change: (LibraryState.Loaded) -> LibraryState.Loaded) {
        mutableState.value = change(state.value as? LibraryState.Loaded ?: return)
    }

    private suspend fun pull() {
        val keys = session.keyHolder.keys ?: return
        val userId = session.keyHolder.userId ?: return
        if (puller == null) return
        if (state.value is LibraryState.Loaded) updateLoaded { it.copy(isRefreshing = true) } else mutableState.value = LibraryState.Loading
        val notes = try {
            // A lock can wipe `keys` while this runs. The read then throws, and shows no notes.
            withContext(work) { LibraryBuilder.build(puller.pull(userId), keys, userId) }
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            // Cancelled by a lock, which cleared the state, while the error was on its way here.
            if (session.keyHolder.keys === keys) fail(error, keys)
            return
        }
        if (session.keyHolder.keys !== keys) return
        val loaded = LibraryState.Loaded(notes)
        // Read again here: the reader may have opened or closed a note while this ran.
        val open = (state.value as? LibraryState.Loaded)?.open?.let { loaded.readable(it.id) }
        search.show(notes)
        mutableState.value = loaded.copy(open = open)
    }

    private fun fail(error: Exception, keys: MasterKey) {
        val failure = when (error) {
            is PlaintextNoteException, is MalformedRowException -> LibraryFailure.UNSAFE_DATA
            is AuthGatewayException -> when (error.reason) {
                AuthGatewayException.Reason.SESSION_REJECTED -> return session.sessionRefused(keys)
                AuthGatewayException.Reason.NETWORK -> LibraryFailure.OFFLINE
                AuthGatewayException.Reason.SERVER -> LibraryFailure.SERVER
            }
            else -> LibraryFailure.SERVER
        }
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
