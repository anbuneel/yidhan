package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.LiveServer
import com.yidhan.core.sync.SchemaCompatibility
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.store.LocalStoreException
import com.yidhan.store.database
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.testTimeSource

/** The stream, its retries and the timed sync (`LiveUpdatesTests.swift`, `LiveUpdatesShouldNotFireTests.swift`). */
@OptIn(ExperimentalCoroutinesApi::class)
class LiveUpdatesTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private val server get() = devices.server
    private val updates = mutableListOf<LiveUpdate>()
    private val syncs get() = updates.count { it is LiveUpdate.Synced }

    /** A stream for each opening, played by [play]. It records when each was opened, in seconds. */
    private inner class Streams(override val userId: LowercaseUuid = ownUser, private val clock: () -> Long, private val play: suspend (opening: Int, emit: suspend (LiveEvent) -> Unit) -> Unit) : LiveServer {
        val openedAt = mutableListOf<Long>()
        var closed = 0

        override fun events(): Flow<LiveEvent> = flow {
            openedAt += clock() / 1000
            try {
                play(openedAt.size) { emit(it) }
                throw SyncFailureException(SyncFailure.noAnswer())
            } finally {
                closed++
            }
        }
    }

    private fun TestScope.streams(play: suspend (opening: Int, emit: suspend (LiveEvent) -> Unit) -> Unit) = Streams(clock = { currentTime }, play = play)

    private fun TestScope.live(streams: LiveServer) =
        LiveUpdates(backgroundScope.drainOf(store, ServerSyncTransport(store, server, devices::now), pullServer = server), streams, testTimeSource)

    private fun TestScope.start(live: LiveUpdates): Job = backgroundScope.launch { live.run { updates += it } }.also { runCurrent() }

    @Test
    fun `a change is stored as it comes, and what came before the stream is pulled`() = runTest {
        devices.otherDeviceMakes(id = noteOne)
        server.changes.clear()
        val stream = Channel<LiveEvent>(Channel.UNLIMITED)
        val live = live(streams { _, emit -> for (event in stream) emit(event) })
        val job = start(live)
        assertFalse(live.isLive.value)
        assertNull(store.note(noteOne))

        stream.send(LiveEvent.Opened)
        runCurrent()
        assertTrue(live.isLive.value)
        assertNotNull(store.note(noteOne))
        assertEquals(1, syncs)

        devices.otherDeviceMakes(id = noteTwo)
        val event = server.changes.single()
        stream.send(event)
        // Again: nothing changes, so the app is told nothing.
        stream.send(event)
        runCurrent()
        assertNotNull(store.note(noteTwo))
        assertEquals(listOf<LiveUpdate>(LiveUpdate.Stored(event)), updates.drop(1))

        job.cancelAndJoin()
        assertFalse(live.isLive.value)
        devices.otherDeviceWrites()
        stream.send(server.changes.last())
        advanceTimeBy(300.seconds)
        assertEquals(devices.sealed(THERE)["content_hash"]!!.toString().trim('"'), store.note(noteOne)!!.contentHash)
        assertEquals(1, syncs)
    }

    @Test
    fun `a stream that fails is opened again after a wait that doubles`() = runTest {
        val streams = streams { _, _ -> }
        start(live(streams))
        advanceTimeBy(250.seconds)
        assertEquals(listOf<Long>(0, 2, 6, 14, 30, 62, 122, 182, 242), streams.openedAt)
        // The timed sync runs all the same.
        assertEquals(4, syncs)
    }

    @Test
    fun `a stream that ends soon after it opened counts as a failure, and a long one does not`() = runTest {
        val streams = streams { opening, emit ->
            emit(LiveEvent.Opened)
            if (opening == 4) delay(120.seconds)
        }
        start(live(streams))
        advanceTimeBy(145.seconds)
        // The fourth lasts two minutes, so the waits start again from the shortest.
        assertEquals(listOf<Long>(0, 2, 6, 14, 136, 140), streams.openedAt)
    }

    @Test
    fun `there is a sync every minute while the stream is quiet`() = runTest {
        val job = start(live(streams { _, _ -> awaitCancellation() }))
        assertEquals(0, syncs)
        advanceTimeBy(181.seconds)
        assertEquals(3, syncs)
        job.cancelAndJoin()
        advanceTimeBy(300.seconds)
        assertEquals(3, syncs)
    }

    @Test
    fun `an ended session, another user or a store that takes no writes ends it, and nothing is asked again`() {
        for ((name, play) in listOf<Pair<String, suspend (suspend (LiveEvent) -> Unit) -> Unit>>(
            "session" to { throw SessionEndedException() },
            "user" to { throw VaultProcedureException(VaultProcedureException.Reason.ACCOUNT_CHANGED) },
            "gate" to { emit -> emit(LiveEvent.NoteDeleted(noteOne)) },
        )) runTest {
            val gate = SchemaGate(SchemaCompatibility.DatabaseBehind(0, 1))
            val closed = database(devices.driver, gate = gate)
            val streams = streams { _, emit -> play(emit) }
            val live = LiveUpdates(backgroundScope.drainOf(closed, FakeTransport()), streams, testTimeSource)
            val error = assertFailsWith<Exception>(name) { live.run { } }
            assertTrue(if (name == "session") error is SessionEndedException else error is LocalStoreException, name)
            advanceTimeBy(300.seconds)
            assertEquals(1, streams.openedAt.size, name)
            assertFalse(live.isLive.value, name)
        }
    }

    @Test
    fun `an edit on both devices opens the conflict screen, whichever way it is found`() = runTest {
        devices.synced()
        devices.edit()
        devices.otherDeviceTrashes()
        val stream = Channel<LiveEvent>(Channel.UNLIMITED)
        start(live(streams { _, emit -> for (event in stream) emit(event) }))
        stream.send(server.changes.last())
        runCurrent()
        assertEquals(1, updates.size)
        assertEquals(listOf(noteOne), store.openConflicts())
        store.dismissConflict(noteOne)
        stream.send(LiveEvent.Opened)
        advanceTimeBy(130.seconds)
        assertEquals(4, updates.size)
        assertEquals(emptyList(), store.openConflicts())
    }
}
