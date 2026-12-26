package com.yidhan.store.sync

import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.LiveServer
import com.yidhan.store.SyncStatus
import com.yidhan.store.addTag
import com.yidhan.store.createTag
import com.yidhan.store.deletePermanently
import com.yidhan.store.moveToTrash
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.setPinned
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout

/**
 * The twin of the iPhone's `-SyncSelfCheck`, for the store and the sync engine: whole stories, with
 * the real cipher and tables, against a server in memory. No network and no real account.
 *
 * `SyncSelfCheckTest` runs it on the JVM and `SyncSelfCheckDeviceTest` on an emulator, where the
 * tables are on Android's own SQLite: 3.22 on Android 9, older than any the JVM tests use. The
 * iPhone's checks of the editor and the session belong to the sessions that build those.
 */
object SyncSelfCheck {
    val checks: List<Pair<String, suspend TwoDevices.() -> Unit>> = listOf(
        "a new note saves here, syncs, and is synced only once confirmed" to {
            create()
            assertEquals(SyncStatus.PENDING, local.syncStatus)
            assertEquals(1, sync().processed)
            assertEquals(SyncStatus.SYNCED, local.syncStatus)
            assertEquals(BASE, serverText)
        },
        "an edit made offline waits, then lands once on reconnect" to {
            synced()
            edit()
            assertEquals(DrainResult(), fullSync(isOnline = { false }).push)
            assertEquals(BASE, serverText)
            fullSync()
            fullSync()
            assertEquals(HERE, serverText)
            assertEquals(1, server.names.count { it == "updateNote" })
        },
        "another device's edit comes live, with its tag, and its own echo does nothing" to {
            synced()
            otherDeviceWrites()
            otherDeviceSetsTag(tagId(1), "Work")
            otherDeviceLinks(noteOne, tagId(1))
            assertEquals(listOf(true, true, true), live())
            assertEquals(THERE, localText)
            edit()
            sync()
            assertEquals(listOf(false), live())
            assertEquals(HERE, localText)
            server.removeTag(tagId(1))
            assertEquals(listOf(true, false), live())
            server.remove(noteOne)
            assertEquals(listOf(true), live())
            assertNull(store.note(noteOne))
            assertEquals(emptyList(), store.queueEntries())
        },
        "edits on both sides keep both; each choice is sent, and a third edit is not lost" to {
            for ((choice, kept) in listOf(ConflictChoice.LOCAL to HERE, ConflictChoice.SERVER to THERE, ConflictChoice.BOTH to THERE)) {
                val devices = TwoDevices().apply { inConflict() }
                assertEquals(listOf(noteOne), devices.store.openConflicts())
                assertEquals(ConflictResult.RESOLVED, devices.resolve(choice))
                devices.sync()
                assertEquals(kept, devices.serverText, "$choice")
                assertEquals(listOf(if (kept == HERE) THERE else HERE), devices.copies().map { it.content }, "$choice")
                assertEquals(emptyList(), devices.store.openConflicts(), "$choice")
            }
            inConflict()
            resolve(ConflictChoice.LOCAL)
            otherDeviceWrites("<p>third</p>")
            assertEquals(1, sync().conflicts)
            assertEquals("<p>third</p>", serverText)
        },
        "Not now keeps the conflict quiet until the reader asks" to {
            inConflict()
            store.dismissConflict(noteOne)
            store.setPinned(noteOne, true, now())
            otherDeviceWrites("<p>later</p>")
            fullSync()
            live()
            assertEquals(emptyList(), store.openConflicts())
            assertEquals(SyncStatus.CONFLICT, local.syncStatus)
            store.offerConflicts(noteTwo)
            assertEquals(emptyList(), store.openConflicts())
            store.offerConflicts(noteOne)
            assertEquals(listOf(noteOne), store.openConflicts())
            store.dismissConflict(noteOne)
            store.offerConflicts()
            assertEquals(listOf(noteOne), store.openConflicts())
        },
        "a note deleted elsewhere under an edit is a conflict, and comes back with its tags" to {
            create()
            val tag = store.createTag("Work", now())
            store.addTag(tag, noteOne, now())
            sync()
            edit()
            server.changes.clear()
            server.remove(noteOne)
            live()
            assertTrue(preview().isDeletedElsewhere)
            sync()
            assertEquals(emptyMap(), server.notes)
            resolve(ConflictChoice.LOCAL)
            sync()
            assertEquals(HERE, serverText)
            assertEquals(setOf("$noteOne:$tag"), server.links)
        },
        "pin, trash, restore and delete each reach the server once and survive a pull" to {
            synced()
            store.setPinned(noteOne, true, now())
            fullSync()
            store.moveToTrash(noteOne, now())
            fullSync()
            assertNotNull(row.value("deleted_at"))
            store.restoreFromTrash(noteOne, now())
            fullSync()
            assertTrue(local.pinned)
            assertNull(row.value("deleted_at"))
            store.moveToTrash(noteOne, now())
            store.deletePermanently(noteOne, now())
            fullSync()
            fullSync()
            assertNull(store.note(noteOne))
            assertEquals(3 to 1, server.names.count { it == "updateNote" } to server.names.count { it == "deleteNote" })
        },
        "the first pull brings the whole library, and later ones what is new" to {
            for (note in listOf(noteOne, noteTwo)) otherDeviceMakes(id = note)
            assertFalse(store.hasWholeLibrary())
            assertEquals(2, pull().pulledNotes)
            assertTrue(store.hasWholeLibrary())
            assertEquals(0, pull().pulledNotes)
        },
        "the live stream stores a change during a sync only after it, and stops when told" to {
            synced()
            val gate = CompletableDeferred<Unit>()
            val stream = Channel<LiveEvent>(Channel.UNLIMITED)
            val updates = Channel<LiveUpdate>(Channel.UNLIMITED)
            val live = object : LiveServer {
                override val userId = ownUser
                override fun events(): Flow<LiveEvent> = flow { for (event in stream) emit(event) }
            }
            val engine = CoroutineScope(Dispatchers.IO).drainOf(store, FakeTransport { _, _ -> SendOutcome.Processed }, pullServer = server)
            server.before = { if (it.name == "tagLinks") gate.await() }
            coroutineScope {
                val running = launch(Dispatchers.IO) { LiveUpdates(engine, live).run { updates.trySend(it) } }
                withTimeout(30.seconds) {
                    val sync = async { engine.fullSync() }
                    while ("tagLinks" !in server.names) delay(5)
                    otherDeviceMakes()
                    stream.send(server.changes.last())
                    assertNull(store.note(noteTwo))
                    gate.complete(Unit)
                    assertEquals(0, sync.await().pull?.deletedNotes)
                    assertTrue(updates.receive() is LiveUpdate.Stored)
                    assertNotNull(store.note(noteTwo))
                }
                running.cancelAndJoin()
            }
        },
    )

    /** Runs every check on tables of its own, then fails with the name of each that failed. */
    suspend fun run() {
        val failures = checks.mapNotNull { (name, check) ->
            runCatching { TwoDevices().check() }.exceptionOrNull()?.let { "$name: $it" to it }
        }
        if (failures.isNotEmpty()) throw AssertionError(failures.joinToString("\n") { it.first }, failures.first().second)
    }
}
