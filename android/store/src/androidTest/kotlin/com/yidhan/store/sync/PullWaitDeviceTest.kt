package com.yidhan.store.sync

import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.core.backup.BackupRestorePlan
import com.yidhan.core.backup.PreparedRestore
import com.yidhan.core.crypto.uuid
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.libraryRows
import com.yidhan.store.restoreBackup
import com.yidhan.store.saveOver
import com.yidhan.store.setPinned
import com.yidhan.store.standing
import com.yidhan.store.tagRows
import com.yidhan.store.testAccount
import java.time.Instant
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking

/**
 * How long the main thread waits for the database while a pull stores its rows, and while the library
 * is read. A restore is one transaction, so a save waits for all of it: nobody saves then. It logs the numbers, because they differ from phone to phone: `adb logcat -s PullTiming`.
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

    /** Every wait of each, in milliseconds, for as long as [work] runs on another thread. */
    private fun LocalNoteDatabase.during(work: () -> Unit): Pair<Long, Map<String, List<Long>>> {
        val isRunning = AtomicBoolean(true)
        var took = 0L
        val worker = thread {
            val start = System.nanoTime()
            work()
            took = (System.nanoTime() - start) / 1_000_000
            isRunning.set(false)
        }
        val waits = asks.associate { (name, _) -> name to mutableListOf<Long>() }
        InstrumentationRegistry.getInstrumentation().runOnMainSync {
            var at = 10_000L
            while (isRunning.get()) for ((name, ask) in asks) {
                val start = System.nanoTime()
                ask(at++)
                waits.getValue(name) += (System.nanoTime() - start) / 1_000_000
                Thread.sleep(5)
            }
        }
        worker.join()
        return took to waits
    }

    private fun measure(notes: Int, step: Long, log: (what: String, Pair<Long, Map<String, List<Long>>>) -> Unit) {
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
            log("nothing", store.during { Thread.sleep(500) })
            log("the first pull", store.during { runBlocking { devices.pull() } })
            assertTrue(store.hasWholeLibrary())
            log("a pull with nothing new", store.during { runBlocking { devices.pull() } })
            log("a read of the whole library", store.during { store.libraryRows() })

            val held = HeldKeys(fakeKey(), ownUser)
            val file = (1..1_000).joinToString(prefix = """{"version":2,"tags":[],"notes":[""", postfix = "]}") { """{"title":"Restored $it","content":"$html"}""" }
            val restore = PreparedRestore.prepare(BackupRestorePlan.read(file.toByteArray(), Instant.now()), held)
            log("a restore of 1000 notes", store.during { store.restoreBackup(restore, emptySet(), 1) })
        }
        LocalNoteDatabase.delete(context, ownUser)
    }

    @Test
    fun aSaveAndATapDuringAPull() {
        // The first run of anything is slow on an emulator, whatever it is.
        measure(notes = 300, PULL_STEP_NANOS) { _, _ -> }
        for (notes in listOf(1_000, 3_000)) for ((way, step) in listOf("in one transaction" to Long.MAX_VALUE, "in steps" to PULL_STEP_NANOS)) {
            measure(notes, step) { what, (took, waits) ->
                val shown = waits.map { (name, all) -> all.sorted().let { "$name longest ${it.last()}, middle ${it[it.size / 2]} of ${it.size}" } }
                Log.i("PullTiming", "PULL-TIMING $notes notes $way, during $what ($took ms): ${shown.joinToString("; ")}")
            }
        }
    }
}
