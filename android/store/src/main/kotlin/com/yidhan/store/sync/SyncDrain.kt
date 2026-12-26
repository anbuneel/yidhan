package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.sync.SyncFailure
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.QueueEntry
import com.yidhan.store.WaitingEntry
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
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
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** `SYNC_BATCH_CONCURRENCY_LIMIT`: how many entries of a batch go at once. */
internal const val SYNC_BATCH_CONCURRENCY_LIMIT = 6

/** What sending one entry came to. */
sealed interface SendOutcome {
    /** The server has the change. */
    data object Processed : SendOutcome

    /** The server has words this device has not seen. The sender has kept both versions. */
    data object Conflict : SendOutcome

    data class Failed(val failure: SyncFailure) : SendOutcome
}

/** The server refused the session, or there is none. Thrown by a [SyncTransport]: nothing more can be sent. */
class SessionEndedException : Exception()

/**
 * Sends one queued change. The drain takes an entry off the queue only after its send returns, so
 * the app can be killed in between and the same entry is sent again. A send must be safe to repeat.
 *
 * An `IOException` counts as no answer. A [LocalStoreException] ends the run and leaves the entry
 * as it was. Any other exception blocks the entry, as on the web.
 */
interface SyncTransport {
    /** Whose session it writes with. */
    val userId: LowercaseUuid

    suspend fun send(entry: QueueEntry): SendOutcome
}

/**
 * Holds sync while the vault's keys change (`pauseSync`, `resumeSync`). A run that has started
 * finishes; a new one waits. One for the whole app: pulls must wait on it too.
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

/** What one run did. */
data class DrainResult(
    val processed: Int = 0,
    /** Failed, and still waiting. */
    val failed: Int = 0,
    val blocked: Int = 0,
    val conflicts: Int = 0,
    /** Not sent: its retry delay is not over, or it is behind one like that. */
    val held: Int = 0,
    /** Exactly as it was: the run ended first, a newer change replaced it, or its outcome could not be written. */
    val untouched: Int = 0,
    /** [SyncDrain.stop], or a store that no longer takes writes, ended the run early. */
    val stopped: Boolean = false,
    /** The reader must sign in again. */
    val sessionEnded: Boolean = false,
    /**
     * When the first delayed change may go again, in milliseconds since 1970. Null with [failed]
     * above 0 means there was no answer: wait for the network, not for a time.
     */
    val nextAttemptAt: Long? = null,
    /** Why changes failed. For the app's own use, never a log. */
    val errors: List<String> = emptyList(),
)

/**
 * Sends the queue (`processQueue` in `src/services/syncEngine.ts`, `SyncDrain.swift`). It reads
 * ciphertext only and needs no key.
 *
 * A run plans from one reading of the queue. A change queued while it runs waits for the next one,
 * so look at [queueCounts] after a run.
 */
class SyncDrain internal constructor(
    private val store: LocalNoteDatabase,
    private val transport: SyncTransport,
    /** Runs belong to this scope and not to who asked for them. It must not be the main thread: a run reads the disk. */
    private val scope: CoroutineScope,
    private val pause: SyncPause,
    private val isOnline: () -> Boolean,
    private val now: () -> Long,
    private val delay: RetryDelay,
) {
    constructor(store: LocalNoteDatabase, transport: SyncTransport, scope: CoroutineScope, pause: SyncPause, isOnline: () -> Boolean) :
        this(store, transport, scope, pause, isOnline, System::currentTimeMillis, RetryDelay())

    private class Run {
        lateinit var result: Deferred<Result<DrainResult>>

        @Volatile
        var isStopped = false
            private set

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
                    body()
                }
            } catch (stop: CancellationException) {
                // The scope around it may have ended instead.
                currentCoroutineContext().ensureActive()
                if (!isStopped) throw stop
            }
        }
    }

    private var current: Run? = null

    /** A run that was stopped may still be writing down an answer when the next one starts. */
    private val oneAtATime = Mutex()

    /**
     * Sends what waits, or joins the run that is on its way, so no change goes twice.
     *
     * Throws [LocalStoreException] when the store takes no writes. If the caller is cancelled the
     * run goes on: [stop] ends it.
     */
    suspend fun drain(): DrainResult {
        val run = synchronized(this) {
            current?.takeUnless { it.isStopped } ?: Run().also { next ->
                next.result = scope.async(start = CoroutineStart.LAZY) { runCatching { perform(next) } }
                current = next
            }
        }
        run.result.invokeOnCompletion { synchronized(this) { if (current === run) current = null } }
        return run.result.await().getOrThrow()
    }

    /**
     * Ends the run: on lock, sign-out, or when the system wants the app to stop. Requests on their
     * way are cancelled and their entries stay as they were. An answer that is already here is
     * still written down.
     */
    fun stop() {
        synchronized(this) { current }?.stop()
    }

    private suspend fun perform(run: Run): DrainResult {
        run.untilStopped { pause.awaitResumed() }
        return oneAtATime.withLock { sendQueue(run) }
    }

    private suspend fun sendQueue(run: Run): DrainResult {
        store.checkWritable(transport.userId)
        if (run.isStopped) return DrainResult(stopped = true)
        if (!isOnline()) return DrainResult()

        var result = blockStale()
        val split = delay.split(store.waitingEntries(), now())
        result = result.copy(held = split.heldCount, nextAttemptAt = split.nextAttemptAt)
        for (batch in buildQueueBatches(split.ready)) {
            for (sent in send(batch, run)) result = result.adding(sent)
        }
        return result.copy(stopped = run.isStopped, sessionEnded = run.sessionEnded)
    }

    private fun blockStale(): DrainResult = try {
        val count = store.blockStaleEntries(now())
        DrainResult(blocked = count, errors = List(count) { STALE_MESSAGE })
    } catch (refused: LocalStoreException) {
        throw refused
    } catch (error: Exception) {
        // The web goes on too: what waits can still be sent.
        DrainResult(errors = listOf(describe(error)))
    }

    /** An entry's outcome, or null for [recorded] when it is as it was. */
    private class Sent(val recorded: Recorded?, val error: String? = null)

    /** Sends one batch and returns when every entry of it has an answer. */
    private suspend fun send(batch: List<WaitingEntry>, run: Run): List<Sent> {
        val sent = arrayOfNulls<Sent>(batch.size)
        val next = AtomicInteger()
        run.untilStopped {
            repeat(minOf(SYNC_BATCH_CONCURRENCY_LIMIT, batch.size)) {
                launch {
                    while (!run.isStopped) {
                        val index = next.getAndIncrement()
                        if (index >= batch.size) break
                        sent[index] = send(batch[index], run)
                    }
                }
            }
        }
        return sent.map { it ?: Sent(null) }
    }

    private suspend fun send(waiting: WaitingEntry, run: Run): Sent {
        var entry: QueueEntry? = null
        return try {
            // Asked again before each send: the account or the schema answer may have changed.
            store.checkWritable(transport.userId)
            entry = store.waitingEntry(waiting.id) ?: return Sent(null)
            val outcome = answer(entry)
            Sent(store.record(outcome, entry, now()), (outcome as? SendOutcome.Failed)?.failure?.lastError)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: LocalStoreException) {
            run.stop()
            Sent(null)
        } catch (_: SessionEndedException) {
            run.sessionEnded = true
            run.stop()
            Sent(null)
        } catch (error: Exception) {
            recordTrouble(entry, error, run)
        }
    }

    private suspend fun answer(entry: QueueEntry): SendOutcome = try {
        transport.send(entry)
    } catch (cancelled: CancellationException) {
        currentCoroutineContext().ensureActive()
        // Not the run's: a `withTimeout` inside the transport ended.
        SendOutcome.Failed(SyncFailure.noAnswer())
    } catch (_: IOException) {
        // Its text can name the server's address, so it is not kept.
        SendOutcome.Failed(SyncFailure.noAnswer())
    } catch (known: LocalStoreException) {
        throw known
    } catch (known: SessionEndedException) {
        throw known
    } catch (error: Exception) {
        SendOutcome.Failed(SyncFailure(describe(error)))
    }

    /** The disk failed around a send. Counts a try, and leaves the entry alone if that fails as well. */
    private fun recordTrouble(entry: QueueEntry?, error: Exception, run: Run): Sent {
        val failure = SyncFailure(describe(error), askedToRetry = true)
        return try {
            Sent(entry?.let { store.recordFailure(failure, it, now()) }, failure.lastError)
        } catch (_: LocalStoreException) {
            run.stop()
            Sent(null, failure.lastError)
        } catch (_: Exception) {
            Sent(null, failure.lastError)
        }
    }

    /** The kind of failure only: the text of an exception can hold what it was working on. */
    private fun describe(error: Exception) = error.javaClass.simpleName

    private fun DrainResult.adding(sent: Sent): DrainResult {
        val all = if (sent.error == null || sent.recorded == Recorded.Sent) errors else errors + sent.error
        return when (val recorded = sent.recorded) {
            null -> copy(untouched = untouched + 1, errors = all)
            Recorded.Sent -> copy(processed = processed + 1)
            Recorded.InConflict -> copy(conflicts = conflicts + 1)
            Recorded.Blocked -> copy(blocked = blocked + 1, errors = all)
            is Recorded.WillRetry -> {
                val due = delay.after(recorded.retryCount).takeIf { it > 0 }?.let { now() + it }
                copy(failed = failed + 1, errors = all, nextAttemptAt = listOfNotNull(nextAttemptAt, due).minOrNull())
            }
        }
    }
}
