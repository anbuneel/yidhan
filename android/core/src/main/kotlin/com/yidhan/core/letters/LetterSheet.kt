package com.yidhan.core.letters

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.VaultKeyHolder
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.ClientVersionGuard
import com.yidhan.core.sync.ClientVersionStatus
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What went wrong, for [LetterCopy.problem]. */
enum class LetterProblem {
    OFFLINE,
    SESSION_ENDED,
    NOT_LOADED,
    NOT_CREATED,
    NOT_STOPPED,
    EXPIRY_NOT_CHANGED,

    /** 30 days were more than the server allows, so the phone's clock is ahead of the server's. */
    CLOCK_AHEAD,

    /** Another device changed the letter meanwhile. Nothing was written over it. */
    CHANGED_ELSEWHERE,
}

enum class LetterNotice {
    CREATED,

    /** The new link took the place of one that worked. */
    REPLACED,
    STOPPED,
}

/**
 * "Share as letter" for one note (`LetterSheetModel.swift`; the web's `ShareModal.tsx`): it reads the
 * note's row, makes or replaces the letter, changes its end and stops it.
 *
 * As on the iPhone, and not as on the web:
 * - A letter is made only of a note that the server has confirmed and the screen shows ([LetterRefusal]).
 *   Stopping one needs neither, so a link that is out can always be stopped.
 * - A new link is one write over the row this sheet has read, and not a stop and then a new letter. If it
 *   fails, the old link still works. A letter that another device has made since is shown, not lost.
 * - The link shows only after the row has been read back with this letter in it.
 * - No request is repeated by itself. When an answer is lost, the letter is kept: the next try first
 *   looks whether the row holds it, so there is never a second key for one tap.
 *
 * The key is in this object only until the link is built, and the link only until [close], which a lock
 * and a sign-out call too. Neither goes into a request, a log, an error or a file, nor into an
 * activity's saved state. The link cannot be shown again: no one has the key.
 *
 * On the session's thread, like [scope].
 */
class LetterSheet(
    val noteId: LowercaseUuid,
    private val server: LetterServer,
    /** The note as it is at that moment, or why it cannot be shared. */
    private val source: () -> LetterSourceRead,
    keys: VaultKeyHolder,
    private val scope: CoroutineScope,
    private val now: () -> Instant = Instant::now,
    private val makeLetter: (LetterPayload) -> NewLetter = LetterCipher::create,
    private val clientVersionGate: ClientVersionGate? = null,
    private val recheckClientVersion: (suspend () -> ClientVersionStatus)? = null,
) {
    enum class Phase {
        LOADING,

        /** The row was not asked for: see [State.refusal]. */
        REFUSED,

        /** The row could not be read: see [State.problem]. */
        NOT_LOADED,

        /** [State.letter] and [State.link] say what there is. */
        READY,
        CREATING,
        STOPPING,
        CHANGING_EXPIRY,
        CLOSED;

        /** A write is on its way. The sheet stays open until its answer. */
        val isWriting get() = this == CREATING || this == STOPPING || this == CHANGING_EXPIRY
    }

    data class State(
        val phase: Phase = Phase.LOADING,
        /** The note's letter on the server, as last read. */
        val letter: LetterState = LetterState.None,
        /** The whole link, from the moment it is made. */
        val link: String? = null,
        /** Why no new letter can be made now. */
        val refusal: LetterRefusal? = null,
        val problem: LetterProblem? = null,
        val notice: LetterNotice? = null,
        /** For the next letter, or the one that is out. */
        val expiry: LetterExpiry = LetterExpiry.STANDARD,
        /** The next link ends in the title's words, which are then no secret. Off, as on the web. */
        val includesTitle: Boolean = false,
        /** No answer came to the last new letter. Until the next try settles that, its end cannot change. */
        val isUnsettled: Boolean = false,
    ) {
        /** Never prints the link. */
        override fun toString() = "State($phase)"
    }

    private val mutableState = MutableStateFlow(State())
    val state: StateFlow<State> = mutableState.asStateFlow()

    /** The row as last read. Every write names it. */
    private var row: LetterRow? = null

    /** The letter [State.link] opens. */
    private var linked: LetterToken? = null

    /** A letter whose write may have been done, though no answer came. */
    private class Pending(
        val letter: NewLetter,
        val write: LetterWrite,
        private val expiry: LetterExpiry,
        /** Of the title and the words. */
        private val contentHash: String,
        private val tags: List<LetterTag>,
    ) {
        /** Whether the same letter would be made now. */
        fun isOf(note: LetterSource, expiry: LetterExpiry) = this.expiry == expiry && contentHash == note.contentHash && tags == note.tags
    }

    private var pending: Pending? = null
    private var running: Job? = null
    private val lock = keys.observeBeforeClear(::close)

    init {
        if (keys.held == null) close()
    }

    /** Tests only: whether a letter's key is still in memory. */
    internal val holdsKey get() = pending?.letter?.key?.isWiped == false

    fun setExpiry(expiry: LetterExpiry) = mutableState.update { if (it.phase == Phase.READY) it.copy(expiry = expiry) else it }

    fun setIncludesTitle(includes: Boolean) = mutableState.update { if (it.phase == Phase.READY) it.copy(includesTitle = includes) else it }

    /** Reads the row, the first time and after a failure. */
    fun load(): Job? {
        if (state.value.phase !in listOf(Phase.LOADING, Phase.REFUSED, Phase.NOT_LOADED)) return null
        if (running?.isActive == true || mayNotRead(look())) return null
        return run(Phase.LOADING, LetterProblem.NOT_LOADED) {
            adopt(ask { letter(noteId) })
            showExpiryOfRow()
            null
        }
    }

    /** The note changed in the store. It may be possible to share it now, or not any more. */
    fun noteChanged() {
        when (state.value.phase) {
            Phase.REFUSED -> load()
            Phase.READY -> look()
            // What runs looks again when it ends.
            else -> Unit
        }
    }

    private val isClientOutdated get() = clientVersionGate?.blocksSends == true

    /** Looks at the note again. When the row may not even be read, the sheet shows only why. */
    private fun look(): LetterSourceRead = source().also { read ->
        val rawRefusal = (read as? LetterSourceRead.Refused)?.refusal
        val effectiveRefusal = when {
            rawRefusal?.blocksReading == true -> rawRefusal
            isClientOutdated -> LetterRefusal.CLIENT_OUTDATED
            else -> rawRefusal
        }
        mutableState.update {
            if (mayNotRead(read)) it.copy(phase = Phase.REFUSED, refusal = effectiveRefusal, problem = null, notice = null) else it.copy(refusal = effectiveRefusal)
        }
    }

    private fun mayNotRead(read: LetterSourceRead) = (read as? LetterSourceRead.Refused)?.refusal?.blocksReading == true

    /** Makes a letter, or a new link in place of the one that is out. */
    fun create(): Job? {
        if (state.value.phase != Phase.READY) return null
        if (isClientOutdated) {
            mutableState.update { it.copy(refusal = LetterRefusal.CLIENT_OUTDATED) }
            return null
        }
        val note = (look() as? LetterSourceRead.Ready)?.source ?: return null
        val expiry = state.value.expiry
        val slugTitle = note.title.takeIf { state.value.includesTitle }
        return run(Phase.CREATING, LetterProblem.NOT_CREATED) {
            if (recheckClientVersion != null) {
                val status = recheckClientVersion.invoke()
                if (ClientVersionGuard.blocksSends(status) || isClientOutdated) {
                    mutableState.update { it.copy(refusal = LetterRefusal.CLIENT_OUTDATED) }
                    return@run null
                }
            }
            val wasLive = row?.state(now()) is LetterState.Live
            val last = pending
            if (last != null) {
                // Its write may be in the row by now.
                val stored = ask { letter(noteId) }
                if (stored?.holds(last.write) == true) {
                    row = stored
                    if (last.isOf(note, expiry)) return@run show(last, stored, slugTitle, wasLive)
                }
            }
            val made = last?.takeIf { it.isOf(note, expiry) } ?: seal(note, expiry)
            val old = row
            try {
                if (old == null) ask { insert(noteId, made.write) } else ask { replace(old, made.write) }
            } catch (failed: LetterServerException) {
                if (!failed.mayHaveBeenDone) forget()
                throw failed
            }
            val stored = ask { letter(noteId) }
            if (stored?.holds(made.write) == true) return@run show(made, stored, slugTitle, wasLive)
            // Another device wrote right after. Its letter is the one that opens.
            forget()
            adopt(stored)
            LetterProblem.CHANGED_ELSEWHERE
        }
    }

    private fun seal(note: LetterSource, expiry: LetterExpiry): Pending {
        forget()
        val time = now()
        val letter = makeLetter(LetterPayload(note.title, note.content, note.tags, time))
        return Pending(letter, LetterWrite(letter.token, letter.encrypted, expiry.from(time)), expiry, note.contentHash, note.tags).also { pending = it }
    }

    private fun show(made: Pending, stored: LetterRow, slugTitle: String?, wasLive: Boolean): LetterProblem? {
        val link = LetterLink.build(LetterLink.ORIGIN, made.letter.token, made.letter.key, slugTitle)
        forget()
        row = stored
        linked = made.letter.token
        val notice = if (wasLive) LetterNotice.REPLACED else LetterNotice.CREATED
        mutableState.update { it.copy(letter = stored.state(now()), link = link, notice = notice) }
        return null
    }

    /** Stops the letter that is out. It goes on when the sheet closes meanwhile, as a lock closes it. */
    fun stop(): Job? {
        val letter = liveRow() ?: return null
        return run(Phase.STOPPING, LetterProblem.NOT_STOPPED) {
            withContext(NonCancellable) { server.stop(letter, now()) }
            currentCoroutineContext().ensureActive()
            val stored = ask { letter(noteId) }
            adopt(stored)
            when {
                stored != null && stored.token != letter.token -> LetterProblem.CHANGED_ELSEWHERE
                stored?.state(now()) is LetterState.Live -> LetterProblem.NOT_STOPPED
                else -> {
                    mutableState.update { it.copy(notice = LetterNotice.STOPPED) }
                    null
                }
            }
        }
    }

    /**
     * Sets a new end for the letter that is out, [expiry] from now. The link stays the same. The same
     * choice again is a change too: it starts the days again.
     */
    fun changeExpiry(expiry: LetterExpiry): Job? {
        if (state.value.isUnsettled) return null
        if (isClientOutdated) {
            mutableState.update { it.copy(refusal = LetterRefusal.CLIENT_OUTDATED) }
            return null
        }
        val letter = liveRow() ?: return null
        val notice = state.value.notice
        return run(Phase.CHANGING_EXPIRY, LetterProblem.EXPIRY_NOT_CHANGED) {
            if (recheckClientVersion != null) {
                val status = recheckClientVersion.invoke()
                if (ClientVersionGuard.blocksSends(status) || isClientOutdated) {
                    mutableState.update { it.copy(refusal = LetterRefusal.CLIENT_OUTDATED) }
                    return@run null
                }
            }
            // The link is still on screen, and so are the words about it.
            mutableState.update { it.copy(expiry = expiry, notice = notice) }
            try {
                val stored = ask { changeExpiry(letter, expiry, now()) }
                adopt(stored)
                if (stored.isSameLetter(letter) && stored.state(now()) is LetterState.Live) return@run null
                showExpiryOfRow()
                LetterProblem.CHANGED_ELSEWHERE
            } catch (refused: LetterServerException) {
                currentCoroutineContext().ensureActive()
                val problem = problem(refused, LetterProblem.EXPIRY_NOT_CHANGED)
                showExpiryOfRow()
                if (problem == LetterProblem.OFFLINE || problem == LetterProblem.SESSION_ENDED) return@run problem
                // The letter was stopped, has expired or was replaced: show what there is.
                adopt(ask { letter(noteId) })
                showExpiryOfRow()
                if (row?.isSameLetter(letter) == false) LetterProblem.CHANGED_ELSEWHERE else problem
            }
        }
    }

    /** The row, when it is one to stop or to change now. */
    private fun liveRow(): LetterRow? {
        if (state.value.phase != Phase.READY || mayNotRead(look())) return null
        // It may have expired while the sheet was open.
        adopt(row)
        return row.takeIf { state.value.letter is LetterState.Live }
    }

    /** Wipes the key and drops the link. Nothing that is still on its way changes anything here. */
    fun close() {
        running?.cancel()
        forget()
        row = null
        linked = null
        mutableState.value = State(Phase.CLOSED)
        lock.close()
    }

    // The parts

    /** Runs [body], one at a time, and shows the problem it returns, or [otherwise] for one it throws. */
    private fun run(phase: Phase, otherwise: LetterProblem, body: suspend () -> LetterProblem?): Job {
        mutableState.update { it.copy(phase = phase, problem = null, notice = null) }
        return scope.launch {
            val problem = try {
                body()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failed: LetterServerException) {
                currentCoroutineContext().ensureActive()
                failed(failed, otherwise)
            } catch (_: Exception) {
                currentCoroutineContext().ensureActive()
                otherwise
            }
            val isRead = phase != Phase.LOADING || problem == null
            mutableState.update { it.copy(phase = if (isRead) Phase.READY else Phase.NOT_LOADED, problem = problem, isUnsettled = pending != null) }
            // The note may have changed while this ran.
            if (isRead) look()
        }.also { running = it }
    }

    private suspend fun failed(failed: LetterServerException, otherwise: LetterProblem): LetterProblem {
        if (failed.failure != LetterServerException.Failure.ALREADY_THERE && failed.failure != LetterServerException.Failure.ROW_CHANGED) return problem(failed, otherwise)
        try {
            adopt(ask { letter(noteId) })
        } catch (_: LetterServerException) {
            // The next write names the old row, so it fails the same way and looks again.
        }
        return LetterProblem.CHANGED_ELSEWHERE
    }

    private fun problem(failed: LetterServerException, otherwise: LetterProblem) = when (failed.failure) {
        LetterServerException.Failure.NO_ANSWER -> LetterProblem.OFFLINE
        LetterServerException.Failure.SESSION_ENDED -> LetterProblem.SESSION_ENDED
        // A shorter time is refused only when the clock is days off, which these words would not explain.
        LetterServerException.Failure.TOO_LONG -> if (state.value.expiry == LetterExpiry.THIRTY_DAYS) LetterProblem.CLOCK_AHEAD else otherwise
        else -> otherwise
    }

    /** One request. After [close], its answer goes nowhere. */
    private suspend fun <R> ask(request: suspend LetterServer.() -> R): R = server.request().also { currentCoroutineContext().ensureActive() }

    /** Shows [stored]. A link it does not open any more goes. */
    private fun adopt(stored: LetterRow?) {
        row = stored
        val letter = stored?.state(now()) ?: LetterState.None
        val opens = letter is LetterState.Live && stored?.token == linked?.value
        if (!opens) linked = null
        mutableState.update { it.copy(letter = letter, link = it.link.takeIf { opens }, notice = it.notice.takeIf { opens }) }
    }

    private fun showExpiryOfRow() {
        val ends = (row?.state(now()) as? LetterState.Live)?.ends ?: return
        mutableState.update { it.copy(expiry = LetterExpiry.covering(ends, now())) }
    }

    private fun forget() {
        pending?.letter?.key?.wipe()
        pending = null
    }
}
