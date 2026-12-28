package com.yidhan.store.sync

import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.job
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * Holds sync while the vault's keys change (`pauseSync`, `resumeSync`). A run that has started
 * finishes; a new one waits. One for the whole app.
 */
class SyncPause {
    private val isPaused = MutableStateFlow(false)

    fun pause() {
        isPaused.value = true
    }

    fun resume() {
        isPaused.value = false
    }

    suspend fun awaitResumed() {
        isPaused.first { !it }
    }
}

/** What one full sync did (`FullSyncResult`). */
data class FullSyncResult(
    /** Null when there was no connection, or the run ended first. A pull that ends early has changed nothing. */
    val pull: PullResult? = null,
    /** Null when the run ended before it. */
    val push: DrainResult? = null,
    /** [SyncEngine.stop], or a store that no longer takes writes, ended the run early. */
    val stopped: Boolean = false,
    /** The reader must sign in again. */
    val sessionEnded: Boolean = false,
)

/** One run, from the call that starts it to its result. */
internal class SyncRun {
    @Volatile
    var isStopped = false
        private set

    /** It has done all it will. What is queued from here on needs another run. */
    @Volatile
    var isOver = false

    @Volatile
    var sessionEnded = false
    private var work: Job? = null

    @Synchronized
    fun stop() {
        isStopped = true
        work?.cancel()
    }

    @Synchronized
    private fun begin(job: Job) {
        work = job
        if (isStopped) job.cancel()
    }

    /** Runs [body] until it ends or the run is stopped. */
    suspend fun untilStopped(body: suspend CoroutineScope.() -> Unit) {
        try {
            coroutineScope {
                begin(coroutineContext.job)
                ensureActive()
                body()
            }
        } catch (stop: CancellationException) {
            // The scope around it may have ended instead.
            currentCoroutineContext().ensureActive()
            if (!isStopped) throw stop
        }
    }
}

/**
 * Runs one store's syncs, one at a time (`fullSync`, `processQueue` and the lock around them in
 * `src/services/syncEngine.ts`, `SyncEngine.swift`). Make one for each open store: a second one
 * would send while the first one pulls.
 */
class SyncEngine internal constructor(
    private val store: LocalNoteDatabase,
    private val puller: SyncPuller,
    private val sender: SyncDrain,
    /** Runs belong to this scope and not to who asked for them. It must not be the main thread: a run reads the disk. */
    private val scope: CoroutineScope,
    private val pause: SyncPause,
    private val isOnline: () -> Boolean,
    private val now: () -> Long = System::currentTimeMillis,
) {
    constructor(
        store: LocalNoteDatabase,
        pullServer: PullServer,
        writeServer: NoteWriteServer,
        scope: CoroutineScope,
        pause: SyncPause,
        isOnline: () -> Boolean,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
    ) : this(
        store,
        SyncPuller(store, pullServer),
        SyncDrain(store, ServerSyncTransport(store, writeServer, clientVersionGate), isOnline, clientVersionGate = clientVersionGate),
        scope,
        pause,
        isOnline,
    )

    /** One kind of run. Callers that ask while one is on its way share it. */
    private inner class Runs<R>(private val body: suspend (SyncRun) -> R) {
        private inner class Current(val run: SyncRun, val result: Deferred<Result<R>>)

        private var current: Current? = null

        private fun start(): Current {
            val run = SyncRun()
            return Current(run, scope.async(start = CoroutineStart.LAZY) { runCatching { alone(run) { body(run) } } })
        }

        suspend fun join(): R {
            val joined = synchronized(this) { current?.takeUnless { it.run.isStopped || it.run.isOver } ?: start().also { current = it } }
            joined.result.invokeOnCompletion { synchronized(this) { if (current === joined) current = null } }
            return joined.result.await().getOrThrow()
        }

        fun stop() {
            synchronized(this) { current }?.run?.stop()
        }
    }

    /** Held from the start of a pull to the end of its push. A stopped run may still be writing down an answer. */
    private val oneAtATime = Mutex()

    private suspend fun <R> alone(run: SyncRun, body: suspend () -> R): R = oneAtATime.withLock {
        run.untilStopped { pause.awaitResumed() }
        // Before the lock goes: whoever gets it next may queue a change and ask for a run.
        try {
            body()
        } finally {
            run.isOver = true
        }
    }

    private val pushes = Runs { sender.send(it) }
    private val fullSyncs = Runs(::pullAndPush)

    /**
     * Sends what waits, or joins the send that is on its way, so no change goes twice.
     *
     * Throws [LocalStoreException] when the store takes no writes. If the caller is cancelled the
     * run goes on: [stop] ends it.
     */
    suspend fun drain(): DrainResult = pushes.join()

    /** Pulls, then sends what waits. Otherwise as [drain]. */
    suspend fun fullSync(): FullSyncResult = fullSyncs.join()

    /**
     * Ends every run: on lock, sign-out, or when the system wants the app to stop. Requests on
     * their way are cancelled. A pull has then changed nothing, and changes that were being sent
     * stay as they were. An answer to one that is already here is still written down.
     */
    fun stop() {
        fullSyncs.stop()
        pushes.stop()
    }

    private suspend fun <R> between(body: suspend () -> R): R =
        withContext(scope.coroutineContext.minusKey(Job)) { oneAtATime.withLock { body() } }

    /**
     * Stores one change that came live. True when something here changed.
     *
     * Never during a run: a pull lists the server's ids before it stores, and would delete a note
     * that arrived in between. A pause does not hold it, as on the web. When the caller is
     * cancelled first, nothing is stored.
     *
     * Throws [LocalStoreException] and [SessionEndedException].
     */
    suspend fun take(event: LiveEvent): Boolean = between { puller.take(event) }

    /**
     * Settles a conflict as the reader chose, once a run on its way has ended. It sends nothing: the
     * change is queued, so ask for a [drain] after it.
     *
     * Throws when nothing was written: [LocalStoreException], or any other error when the vault has
     * locked or the disk fails. The conflict is then as it was.
     */
    suspend fun resolveConflict(shown: ConflictPreview, choice: ConflictChoice, held: HeldKeys): ConflictResult =
        between { store.resolveConflict(shown, choice, held, now()) }

    /**
     * Lets every blocked change wait again, once a run on its way has ended: an entry that is being
     * sent must not change under its send. It sends nothing, so ask for a run after it. Returns how
     * many were blocked.
     *
     * Only for the reader, and never by a clock: a server that refuses for good would be asked for ever.
     *
     * Throws [LocalStoreException] when the store takes no writes.
     */
    suspend fun retryBlocked(): Int = between { store.retryBlockedEntries(now()) }

    private suspend fun pullAndPush(run: SyncRun): FullSyncResult {
        var pull: PullResult? = null
        try {
            run.untilStopped { if (isOnline()) pull = puller.pull() }
        } catch (_: SessionEndedException) {
            return FullSyncResult(sessionEnded = true)
        }
        if (run.isStopped) return FullSyncResult(pull, stopped = true)
        if (sender.clientVersionGate.blocksSends) return FullSyncResult(pull, push = null, stopped = false, sessionEnded = false)
        // Also after a pull with errors, or one that was refused: the words here are safer on the server.
        val push = sender.send(run)
        return FullSyncResult(pull, push, push.stopped, push.sessionEnded)
    }
}
