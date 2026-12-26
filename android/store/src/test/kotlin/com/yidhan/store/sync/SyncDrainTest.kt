package com.yidhan.store.sync

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.yidhan.core.store.SAVED_AT
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.ownUser
import com.yidhan.core.store.stranger
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.store.LocalStoreException
import com.yidhan.store.LocalStoreException.Reason
import com.yidhan.store.QueueEntry
import com.yidhan.store.QueueOperation
import com.yidhan.store.QueueStatus
import com.yidhan.store.database
import com.yidhan.store.jvmDriver
import com.yidhan.store.run
import java.io.File
import java.io.IOException
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout

private val BEHIND = SchemaCompatibility.DatabaseBehind(0, 1)

/**
 * `processQueue`, `pauseSync` and `resumeSync` in `src/services/syncEngine.queue.test.ts`. The
 * web's names are kept where the case is the same. Those of its tests that need a real write to
 * the server come with the writes (K5-2) and the conflicts (K5-4).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class SyncDrainTest {
    private val driver = jvmDriver()
    private val gate = SchemaGate()
    private val store = database(driver, gate = gate)

    private fun change(entry: QueueEntry, set: String) = driver.run("UPDATE syncQueue SET $set WHERE id = ${entry.id}")
    private fun one(entry: QueueEntry) = store.queueEntries().single { it.id == entry.id }

    /** Makes the table refuse to delete or change an entry, as a full disk would. */
    private fun refuse(vararg statements: String) = statements.forEach {
        driver.run("CREATE TRIGGER refuse$it BEFORE $it ON syncQueue BEGIN SELECT RAISE(ABORT, 'fake disk full'); END")
    }

    // Where it must not send

    @Test
    fun `should return zero counts for empty queue`() = runTest {
        val transport = FakeTransport()
        assertEquals(DrainResult(), drainOf(store, transport).drain())
        assertEquals(emptyList(), transport.sent)
    }

    @Test
    fun `should return early when offline (no queue processing)`() = runTest {
        val stale = store.pin(at = SAVED_AT - 48 * HOUR)
        change(stale, "retryCount = 3")
        val before = store.queueEntries()
        val transport = FakeTransport()
        assertEquals(DrainResult(), drainOf(store, transport, isOnline = { false }).drain())
        assertEquals(emptyList(), transport.sent)
        // Not even marked as stuck: it has not been tried.
        assertEquals(before, store.queueEntries())
    }

    @Test
    fun `an account that may not edit, or another user's transport, sends nothing`() = runTest {
        store.pin()
        val before = store.queueEntries()
        val closed = database(driver, setting = TestAccountSetting(null))
        for ((reason, refusing, transport) in listOf(
            Triple(Reason.EDITING_NOT_ALLOWED, closed, FakeTransport()),
            Triple(Reason.WRONG_USER, store, FakeTransport(stranger)),
        )) {
            assertEquals(reason, assertFailsWith<LocalStoreException> { drainOf(refusing, transport).drain() }.reason)
            assertEquals(emptyList(), transport.sent)
        }
        assertEquals(before, store.queueEntries())
    }

    @Test
    fun `a database that is behind sends nothing, and no answer lets it send`() = runTest {
        store.pin()
        val transport = FakeTransport()
        val drain = drainOf(store, transport)
        gate.compatibility = BEHIND
        assertEquals(Reason.DATABASE_BEHIND, assertFailsWith<LocalStoreException> { drain.drain() }.reason)
        assertEquals(emptyList(), transport.sent)
        gate.compatibility = SchemaCompatibility.Unknown
        assertEquals(DrainResult(processed = 1), drain.drain())
    }

    @Test
    fun `a gate that closes during a run ends it, and nothing more is written`() = runTest {
        repeat(8) { store.tagCreate(tagId(it)) }
        val before = store.queueEntries()
        val transport = FakeTransport { _, _ -> gate.compatibility = BEHIND; SendOutcome.Processed }
        val result = drainOf(store, transport).drain()
        assertEquals(DrainResult(untouched = 8, stopped = true), result)
        assertEquals(1, transport.sent.size)
        assertEquals(before, store.queueEntries())
    }

    @Test
    fun `a gate that closes between two sends is seen before the second`() = runTest {
        store.pin()
        val fade = store.fade()
        // Runs after the pin's outcome is written and before the fade's batch.
        val transport = FakeTransport { _, _ -> SendOutcome.Processed.also { launch { gate.compatibility = BEHIND } } }
        assertEquals(DrainResult(processed = 1, untouched = 1, stopped = true), drainOf(store, transport).drain())
        assertEquals(1, transport.sent.size)
        assertEquals(listOf(fade), store.queueEntries())
    }

    @Test
    fun `a blocked entry is not sent, and a stale one is blocked and not sent`() = runTest {
        val blocked = store.pin(noteOne)
        change(blocked, "status = 'blocked'")
        val stale = store.pin(noteTwo, at = SAVED_AT - 48 * HOUR)
        change(stale, "retryCount = 3")
        val transport = FakeTransport()
        assertEquals(DrainResult(blocked = 1, errors = listOf(STALE_MESSAGE)), drainOf(store, transport).drain())
        assertEquals(emptyList(), transport.sent)
        assertEquals(QueueStatus.BLOCKED, one(stale).status)
    }

    @Test
    fun `a stale create is sent`() = runTest {
        val create = store.tagCreate(at = SAVED_AT - 48 * HOUR)
        change(create, "retryCount = 4")
        assertEquals(DrainResult(processed = 1), drainOf(store, FakeTransport()).drain())
    }

    // Nothing goes twice

    @Test
    fun `should deduplicate concurrent processQueue calls`() = runTest {
        repeat(3) { store.tagCreate(tagId(it)) }
        val transport = FakeTransport { _, _ -> delay(10); SendOutcome.Processed }
        val drain = drainOf(store, transport)
        val results = List(3) { async { drain.drain() } }.map { it.await() }
        assertEquals(List(3) { DrainResult(processed = 3) }, results)
        assertEquals(3, transport.sent.size)
        // The next call is a new run.
        store.pin()
        assertEquals(DrainResult(processed = 1), drain.drain())
    }

    @Test
    fun `a caller that goes away does not end the run`() = runTest {
        store.pin()
        val transport = FakeTransport { _, _ -> delay(10); SendOutcome.Processed }
        val drain = drainOf(store, transport)
        val caller = launch { drain.drain() }
        runCurrent()
        caller.cancelAndJoin()
        assertEquals(DrainResult(processed = 1), drain.drain())
        assertEquals(1, transport.sent.size)
    }

    /** The app is killed after the server's answer and before the queue is written. */
    @Test
    fun `a change sent and not written down is there after a restart, and goes once more`() {
        val directory = Files.createTempDirectory("yidhan-drain").toFile()
        try {
            val file = File(directory, "notes.sqlite")
            val first = jvmDriver(file)
            val entry = database(first).pin()
            first.run("CREATE TRIGGER killed BEFORE DELETE ON syncQueue BEGIN SELECT RAISE(ABORT, 'killed'); END")
            first.run("CREATE TRIGGER killedToo BEFORE UPDATE ON syncQueue BEGIN SELECT RAISE(ABORT, 'killed'); END")
            runTest {
                val result = drainOf(database(first), FakeTransport()).drain()
                assertEquals(0 to 1, result.processed to result.untouched)
            }
            first.run("DROP TRIGGER killed")
            first.run("DROP TRIGGER killedToo")
            first.close()

            val again = database(JdbcSqliteDriver("jdbc:sqlite:$file"))
            assertEquals(listOf(entry), again.queueEntries())
            val transport = FakeTransport()
            runTest { assertEquals(DrainResult(processed = 1), drainOf(again, transport).drain()) }
            assertEquals(listOf(entry), transport.sent)
            assertEquals(emptyList(), again.queueEntries())
            again.close()
        } finally {
            directory.deleteRecursively()
        }
    }

    @Test
    fun `a change replaced while it is sent is not brought back`() = runTest {
        for (outcome in listOf(SendOutcome.Processed, failed(503), failed(400))) {
            driver.run("DELETE FROM syncQueue")
            store.pin(pinned = true)
            lateinit var newer: QueueEntry
            drainOf(store, FakeTransport { _, _ -> outcome.also { newer = store.pin(pinned = false) } }).drain()
            assertEquals(listOf(newer), store.queueEntries())
        }
    }

    @Test
    fun `a change replaced before its turn is not sent`() = runTest {
        store.pin(pinned = true)
        store.fade()
        // The fade is in the second batch. The reader restores the note during the first.
        val transport = FakeTransport { entry, _ ->
            if (entry.operation == QueueOperation.PIN) store.queued(QueueOperation.RESTORE, QueuedEntity.Note(noteOne))
            SendOutcome.Processed
        }
        val drain = drainOf(store, transport)
        assertEquals(DrainResult(processed = 1, untouched = 1), drain.drain())
        assertEquals(DrainResult(processed = 1), drain.drain())
        assertEquals(listOf(QueueOperation.PIN, QueueOperation.RESTORE), transport.sent.map { it.operation })
    }

    // Stop, as on lock and sign-out

    @Test
    fun `a stop cancels what is on its way and leaves every other entry as it was`() = runTest {
        repeat(8) { store.tagCreate(tagId(it)) }
        val before = store.queueEntries()
        val transport = FakeTransport { entry, _ -> if (entry.id == before[0].id) SendOutcome.Processed else awaitCancellation() }
        val drain = drainOf(store, transport)
        val run = async { drain.drain() }
        runCurrent()
        assertEquals(7, transport.sent.size)
        drain.stop()
        assertEquals(DrainResult(processed = 1, untouched = 7, stopped = true), run.await())
        assertEquals(before.drop(1), store.queueEntries())

        // A run after it sends the rest, once each.
        val rest = FakeTransport()
        assertEquals(DrainResult(processed = 7), drainOf(store, rest).drain())
        assertEquals(before.drop(1).map { it.clientMutationId }, rest.sentIds)
    }

    @Test
    fun `an answer that came before the stop is written down, and nothing else starts`() = runTest {
        repeat(8) { store.tagCreate(tagId(it)) }
        // In a later batch.
        store.pin()
        val before = store.queueEntries()
        lateinit var drain: SyncEngine
        val transport = FakeTransport { _, _ -> drain.stop(); SendOutcome.Processed }
        drain = drainOf(store, transport)
        assertEquals(DrainResult(processed = 1, untouched = 8, stopped = true), drain.drain())
        assertEquals(1, transport.sent.size)
        assertEquals(before.drop(1), store.queueEntries())
    }

    @Test
    fun `a run asked for right after a stop does its own work, once the first has ended`() = runTest {
        store.pin()
        val transport = FakeTransport { _, attempt -> if (attempt == 1) awaitCancellation() else SendOutcome.Processed }
        val drain = drainOf(store, transport)
        val stopped = async { drain.drain() }
        runCurrent()
        drain.stop()
        assertEquals(DrainResult(processed = 1), drain.drain())
        assertTrue(stopped.await().stopped)
        assertEquals(1, transport.mostAtOnce)
    }

    @Test
    fun `a run after a stop waits for an answer that cannot be cancelled, and does not send it again`() = runTest {
        store.pin()
        val transport = FakeTransport { _, _ -> withContext(NonCancellable) { delay(10) }.let { SendOutcome.Processed } }
        val drain = drainOf(store, transport)
        val stopped = async { drain.drain() }
        runCurrent()
        drain.stop()
        assertEquals(DrainResult(), drain.drain())
        assertEquals(DrainResult(processed = 1, stopped = true), stopped.await())
        assertEquals(1, transport.sent.size)
    }

    @Test
    fun `an ended session stops the run and blames no change`() = runTest {
        store.pin()
        store.fade()
        val before = store.queueEntries()
        val transport = FakeTransport { _, _ -> throw SessionEndedException() }
        assertEquals(DrainResult(untouched = 2, stopped = true, sessionEnded = true), drainOf(store, transport).drain())
        assertEquals(1, transport.sent.size)
        assertEquals(before, store.queueEntries())
    }

    // Order

    @Test
    fun `a link starts after its slow note, and two changes to one note never cross`() = runTest {
        store.apply(fakeWrite("t", "<p>x</p>", isNew = true))
        store.tagCreate(tagId(1))
        store.addTag(noteOne, tagId(1))
        store.pin()
        store.fade()
        val transport = FakeTransport { entry, _ ->
            if (entry.operation == QueueOperation.CREATE && entry.entityId == "$noteOne") delay(80)
            SendOutcome.Processed
        }
        assertEquals(DrainResult(processed = 5), drainOf(store, transport).drain())
        assertEquals(
            listOf(
                "start create $noteOne", "start create ${tagId(1)}", "end create ${tagId(1)}", "end create $noteOne",
                "start pin $noteOne", "end pin $noteOne", "start soft_delete $noteOne", "end soft_delete $noteOne",
                "start add_tag $noteOne:${tagId(1)}", "end add_tag $noteOne:${tagId(1)}",
            ),
            transport.events,
        )
    }

    @Test
    fun `should process independent entities in parallel batches`() = runTest {
        store.apply(fakeWrite("t", "<p>x</p>", isNew = true))
        store.tagCreate()
        val both = CompletableDeferred<Unit>()
        val transport = FakeTransport { entry, _ ->
            if (entry.entityId == "$noteOne") both.await() else both.complete(Unit)
            SendOutcome.Processed
        }
        assertEquals(DrainResult(processed = 2), drainOf(store, transport).drain())
    }

    @Test
    fun `should cap concurrency within a batch`() = runTest {
        repeat(SYNC_BATCH_CONCURRENCY_LIMIT + 2) { store.tagCreate(tagId(it)) }
        val first = CompletableDeferred<Unit>()
        val others = CompletableDeferred<Unit>()
        val transport = FakeTransport { entry, _ ->
            (if (entry.entityId == "${tagId(0)}") first else others).await()
            SendOutcome.Processed
        }
        val run = async { drainOf(store, transport).drain() }
        runCurrent()
        assertEquals(SYNC_BATCH_CONCURRENCY_LIMIT, transport.sent.size)
        first.complete(Unit)
        runCurrent()
        assertEquals(SYNC_BATCH_CONCURRENCY_LIMIT + 1, transport.sent.size)
        others.complete(Unit)
        assertEquals(DrainResult(processed = SYNC_BATCH_CONCURRENCY_LIMIT + 2), run.await())
        assertEquals(SYNC_BATCH_CONCURRENCY_LIMIT, transport.mostAtOnce)
    }

    // What a failure does to its entry

    private fun TestScope.failing(retries: Int = 0, respond: suspend () -> SendOutcome): Pair<SyncEngine, QueueEntry> {
        driver.run("DELETE FROM syncQueue")
        val entry = store.pin()
        change(entry, "retryCount = $retries")
        return drainOf(store, FakeTransport { _, _ -> respond() }) to entry
    }

    @Test
    fun `never blocks a change however often the connection drops`() = runTest {
        for (dropped in listOf<suspend () -> SendOutcome>(
            { throw IOException("no route to host.example") },
            { withTimeout(5) { awaitCancellation() } },
        )) {
            val (drain, entry) = failing(retries = 4, dropped)
            repeat(7) {
                val result = drain.drain()
                assertEquals(1 to 0, result.failed to result.blocked)
                assertFalse(result.stopped)
            }
            val left = one(entry)
            assertEquals(QueueStatus.PENDING to 4L, left.status to left.retryCount)
            assertEquals("No answer from the server", left.lastError)
        }
    }

    @Test
    fun `should increment retry count on retryable network error`() = runTest {
        val (drain, entry) = failing { failed(503, message = "busy") }
        assertEquals(DrainResult(failed = 1, errors = listOf("busy")), drain.drain())
        assertEquals(entry.copy(retryCount = 1, lastError = "busy", lastAttemptAt = SAVED_AT), one(entry))
    }

    @Test
    fun `should block entry after max retries (5)`() = runTest {
        val (drain, entry) = failing { failed(503, message = "service unavailable") }
        repeat(4) { assertEquals(1, drain.drain().failed) }
        assertEquals(DrainResult(blocked = 1, errors = listOf("service unavailable")), drain.drain())
        val blocked = entry.copy(
            retryCount = 5, status = QueueStatus.BLOCKED, lastError = "service unavailable", lastAttemptAt = SAVED_AT, blockedAt = SAVED_AT,
        )
        assertEquals(blocked, one(entry))
        assertEquals(DrainResult(), drain.drain())
    }

    @Test
    fun `should block non-retryable failures instead of dropping them`() = runTest {
        for ((trouble, lastError) in listOf<Pair<suspend () -> SendOutcome, String>>(
            suspend { failed(400, message = "permission denied") } to "permission denied",
            // Its text could hold what the transport was working on.
            suspend { throw IllegalStateException("secret") } to "IllegalStateException",
        )) {
            val (drain, entry) = failing(respond = trouble)
            assertEquals(DrainResult(blocked = 1, errors = listOf(lastError)), drain.drain())
            assertEquals(Triple(QueueStatus.BLOCKED, 1L, lastError), one(entry).let { Triple(it.status, it.retryCount, it.lastError) })
        }
    }

    @Test
    fun `does not retry a server error merely because its message says network`() = runTest {
        val (drain, entry) = failing { failed(code = "42501", message = "network access is forbidden by policy") }
        assertEquals(1, drain.drain().blocked)
        assertEquals(QueueStatus.BLOCKED, one(entry).status)
    }

    @Test
    fun `does not suppress a delete error whose message says 0 rows`() = runTest {
        store.queued(QueueOperation.DELETE, QueuedEntity.Note(noteOne))
        val result = drainOf(store, FakeTransport { _, _ -> failed(403, "42501", "permission denied after 0 rows") }).drain()
        assertEquals(0 to 1, result.processed to result.blocked)
        assertEquals("[42501] permission denied after 0 rows", store.queueEntries().single().lastError)
    }

    @Test
    fun `should block exhausted exception paths without writing pending retry metadata first`() = runTest {
        val (drain, entry) = failing(retries = 4) { SendOutcome.Processed }
        // Taking the entry off fails, and so would writing it as waiting.
        refuse("DELETE")
        driver.run(
            "CREATE TRIGGER noRetry BEFORE UPDATE ON syncQueue WHEN new.status = 'pending' BEGIN SELECT RAISE(ABORT, 'written as waiting'); END",
        )
        val result = drain.drain()
        assertEquals(0 to 1, result.failed to result.blocked)
        assertEquals(QueueStatus.BLOCKED to 5L, one(entry).let { it.status to it.retryCount })
    }

    @Test
    fun `changes go out even when stale ones cannot be marked`() = runTest {
        val stale = store.pin(noteTwo, at = SAVED_AT - 48 * HOUR)
        change(stale, "retryCount = 3")
        refuse("UPDATE")
        assertEquals(1, drainOf(store, FakeTransport()).drain().processed)
    }

    @Test
    fun `a link the server has is done, and one ahead of its note waits`() = runTest {
        store.addTag(noteOne, tagId(1))
        val early = store.addTag(noteTwo, tagId(1))
        val transport = FakeTransport { entry, _ -> if (entry.id == early.id) failed(409, "23503") else failed(409, "23505") }
        val result = drainOf(store, transport).drain()
        assertEquals(1 to 1, result.processed to result.failed)
        assertEquals(listOf(early.id to QueueStatus.PENDING), store.queueEntries().map { it.id to it.status })
    }

    @Test
    fun `a duplicate key on anything but a new link is a failure`() = runTest {
        store.tagCreate()
        assertEquals(1, drainOf(store, FakeTransport { _, _ -> failed(409, "23505") }).drain().blocked)
    }

    @Test
    fun `a failed batch drops, reorders and repeats nothing`() = runTest {
        val tags = List(5) { store.tagCreate(tagId(it)) }
        val failing = listOf(tags[1], tags[3])
        val result = drainOf(store, FakeTransport { entry, _ -> if (entry in failing) failed(500) else SendOutcome.Processed }).drain()
        assertEquals(3 to 2, result.processed to result.failed)
        assertEquals(failing.map { it.copy(retryCount = 1, lastError = "fake failure", lastAttemptAt = SAVED_AT) }, store.queueEntries())
        val again = FakeTransport()
        assertEquals(DrainResult(processed = 2), drainOf(store, again).drain())
        assertEquals(failing.map { it.clientMutationId }, again.sentIds)
    }

    @Test
    fun `a conflict takes the entry off and is counted`() = runTest {
        store.pin()
        assertEquals(DrainResult(conflicts = 1), drainOf(store, FakeTransport { _, _ -> SendOutcome.Conflict }).drain())
        assertEquals(emptyList(), store.queueEntries())
    }

    @Test
    fun `a failed change waits out its delay with its links, and then goes`() = runTest {
        var time = SAVED_AT
        store.apply(fakeWrite("t", "<p>x</p>", isNew = true))
        val transport = FakeTransport { _, attempt -> if (attempt == 1) failed(503) else SendOutcome.Processed }
        val drain = drainOf(store, transport, delay = RetryDelay(), now = { time })
        assertEquals(time + 5_000, drain.drain().nextAttemptAt)
        store.addTag()
        time += 4_999
        assertEquals(DrainResult(held = 2, nextAttemptAt = SAVED_AT + 5_000), drain.drain())
        assertEquals(1, transport.sent.size)
        time += 1
        assertEquals(1, drain.drain().processed)
        assertEquals(3, transport.sent.size)
    }

    // Pause

    @Test
    fun `should gate processQueue while paused and release on resume`() = runTest {
        store.pin()
        val pause = SyncPause()
        // Twice does not need two resumes.
        pause.pause()
        pause.pause()
        val transport = FakeTransport()
        val run = async { drainOf(store, transport, pause).drain() }
        delay(50)
        assertFalse(run.isCompleted)
        assertEquals(emptyList(), transport.sent)
        pause.resume()
        assertEquals(DrainResult(processed = 1), run.await())
    }

    @Test
    fun `should no-op when resuming without pause`() = runTest {
        store.pin()
        assertEquals(DrainResult(processed = 1), drainOf(store, FakeTransport(), SyncPause().apply { resume() }).drain())
    }

    @Test
    fun `a run that is under way finishes when sync is paused`() = runTest {
        store.pin()
        store.fade()
        val pause = SyncPause()
        val transport = FakeTransport { _, _ -> pause.pause(); SendOutcome.Processed }
        assertEquals(DrainResult(processed = 2), drainOf(store, transport, pause).drain())
    }

    @Test
    fun `a stop ends a run that waits for a pause`() = runTest {
        store.pin()
        val transport = FakeTransport()
        val drain = drainOf(store, transport, SyncPause().apply { pause() })
        val run = async { drain.drain() }
        runCurrent()
        drain.stop()
        assertEquals(DrainResult(stopped = true), run.await())
        assertEquals(emptyList(), transport.sent)
    }
}
