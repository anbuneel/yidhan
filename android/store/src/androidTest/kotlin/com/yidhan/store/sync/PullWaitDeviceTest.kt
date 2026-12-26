package com.yidhan.store.sync

import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.core.crypto.uuid
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.libraryRows
import com.yidhan.store.saveOver
import com.yidhan.store.setPinned
import com.yidhan.store.standing
import com.yidhan.store.tagRows
import com.yidhan.store.testAccount
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

/**
 * How long the main thread waits for the database while a pull stores its rows, and while the library
 * is read. It logs the numbers, because they differ from phone to phone: `adb logcat -s PullTiming`.
 */
class PullWaitDeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    /** What the app asks of the store on the main thread, for one save and for one tap on a pin. */
    private val asks = listOf<Pair<String, LocalNoteDatabase.(Long) -> Unit>>(
        "save" to { at ->
            val write = fakeWrite("t", "<p>$at</p>", at = at)
            saveOver(write, note(noteOne)!!.contentHash)
            queueCounts()
            standing(noteOne, write.encrypted.contentHash)
        },
        "pin" to { at ->
            setPinned(noteOne, !note(noteOne)!!.pinned, at)
            queueCounts()
            standing(noteOne, null)
            libraryRows(noteOne)
            tagRows()
        },
    )

    /** The longest of each, in milliseconds, for as long as [work] runs on another thread. */
    private fun LocalNoteDatabase.longestDuring(work: () -> Unit): Pair<Long, Map<String, Long>> {
        val isRunning = AtomicBoolean(true)
        var took = 0L
        val worker = thread {
            val start = System.nanoTime()
            work()
            took = (System.nanoTime() - start) / 1_000_000
            isRunning.set(false)
        }
        val longest = mutableMapOf<String, Long>()
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            var at = 10_000L
            while (isRunning.get()) for ((name, ask) in asks) {
                val start = System.nanoTime()
                ask(at++)
                longest.merge(name, (System.nanoTime() - start) / 1_000_000, ::maxOf)
                Thread.sleep(5)
            }
        }
        worker.join()
        return took to longest
    }

    @Test
    fun aSaveAndATapDuringAPull() {
        for (notes in listOf(1_000, 3_000)) for ((way, step) in listOf("in one transaction" to Long.MAX_VALUE, "in steps" to PULL_STEP_NANOS)) {
            LocalNoteDatabase.delete(context, ownUser)
            LocalNoteDatabase.open(context, ownUser, testAccount, SchemaGate()).use { store ->
                val devices = TwoDevices(store)
                store.pullStepNanos = step
                devices.create()
                // About 4 KB of ciphertext each, a tag on every note, and one in ten tagged twice.
                val html = "<p>${"Made-up words for one note. ".repeat(100)}</p>"
                val tags = (1..20).map { tagId(it).also { tag -> devices.otherDeviceSetsTag(tag, "Tag $tag".takeLast(20)) } }
                for (number in 1..notes) {
                    val id = uuid("a0e1d2c3-dddd-4bbb-8ccc-%012d".format(number))
                    devices.otherDeviceMakes(html, id)
                    devices.otherDeviceLinks(id, tags[number % 20])
                    if (number % 10 == 0) devices.otherDeviceLinks(id, tags[(number + 1) % 20])
                }
                fun log(what: String, during: Pair<Long, Map<String, Long>>) =
                    Log.i("PullTiming", "PULL-TIMING $notes notes $way, $what: ${during.first} ms, longest wait ${during.second} ms")

                log("alone", store.longestDuring { Thread.sleep(500) })
                val first = store.longestDuring { runBlocking { devices.pull() } }
                log("the first pull", first)
                log("a pull with nothing new", store.longestDuring { runBlocking { devices.pull() } })
                log("a read of the whole library", store.longestDuring { store.libraryRows() })
                assertTrue(first.second.size == asks.size)
                assertTrue(store.hasWholeLibrary())
            }
        }
        LocalNoteDatabase.delete(context, ownUser)
    }
}
