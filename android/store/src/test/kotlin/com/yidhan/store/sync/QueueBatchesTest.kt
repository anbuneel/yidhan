package com.yidhan.store.sync

import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.store.QueueEntityType
import com.yidhan.store.QueueEntityType.NOTE
import com.yidhan.store.QueueEntityType.NOTE_TAG
import com.yidhan.store.QueueEntityType.TAG
import com.yidhan.store.QueueOperation
import com.yidhan.store.WaitingEntry
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

private const val NOW = 1_000_000L

/** `buildQueueBatches` in `src/services/syncEngine.state.test.ts`, and the iPhone's retry delay. */
class QueueBatchesTest {
    private var lastId = 0L

    private fun entry(
        type: QueueEntityType,
        id: String,
        operation: QueueOperation = QueueOperation.UPDATE,
        retries: Long = 0,
        lastAttemptAt: Long? = null,
    ) = WaitingEntry(++lastId, operation, type, id, retries, lastAttemptAt)

    private fun link(note: Any, tag: Any) = entry(NOTE_TAG, "$note:$tag", QueueOperation.ADD_TAG)

    // Where they must not share

    /** Random queues, in the order the store reads them. */
    @Test
    fun `a tag link never shares a batch with a note or tag, and comes after its own`() {
        val random = Random(168)
        val notes = List(4) { "note$it" }
        val tags = List(3) { "tag$it" }
        repeat(500) {
            val queue = List(random.nextInt(1, 25)) {
                when (random.nextInt(3)) {
                    0 -> entry(NOTE, notes.random(random), listOf(QueueOperation.CREATE, QueueOperation.PIN, QueueOperation.DELETE).random(random))
                    1 -> entry(TAG, tags.random(random), listOf(QueueOperation.CREATE, QueueOperation.UPDATE).random(random))
                    else -> link(notes.random(random), tags.random(random))
                }
            }.sortedBy { if (it.operation == QueueOperation.CREATE) 0 else if (it.entityType != NOTE_TAG) 1 else 2 }
            val batches = buildQueueBatches(queue)
            assertEquals(queue, batches.flatten())
            for (batch in batches) {
                assertEquals(1, batch.distinctBy { it.entityType == NOTE_TAG }.size)
                assertEquals(batch.size, batch.distinctBy { it.entityType to it.entityId }.size)
            }
            val batchOf = batches.flatMapIndexed { index, batch -> batch.map { it.id to index } }.toMap()
            for (parent in queue.filter { it.entityType != NOTE_TAG }) {
                for (link in queue.filter { it.entityType == NOTE_TAG && parent.entityId in it.entityId.split(":") }) {
                    assertTrue(batchOf.getValue(link.id) > batchOf.getValue(parent.id))
                }
            }
        }
    }

    @Test
    fun `starts a new batch when the same entity appears twice`() {
        val (first, second) = entry(NOTE, "n") to entry(NOTE, "n", QueueOperation.PIN)
        assertEquals(listOf(listOf(first), listOf(second)), buildQueueBatches(listOf(first, second)))
    }

    @Test
    fun `uses noteTag operations as a dependency barrier`() {
        val queue = listOf(entry(NOTE, "n"), link("n", "t"), entry(TAG, "t"))
        assertEquals(queue.map(::listOf), buildQueueBatches(queue))
    }

    // Where they must

    @Test
    fun `allows independent noteTag operations to share a batch`() {
        val queue = listOf(link("n", "t"), link("n", "u"))
        assertEquals(listOf(queue), buildQueueBatches(queue))
    }

    @Test
    fun `notes and tags share a batch, even with the same id, and nothing makes no batch`() {
        val queue = listOf(entry(NOTE, "a"), entry(TAG, "a"), entry(NOTE, "b"))
        assertEquals(listOf(queue), buildQueueBatches(queue))
        assertEquals(emptyList(), buildQueueBatches(emptyList()))
    }

    // The retry delay

    private val delay = RetryDelay(firstMillis = 1000)

    @Test
    fun `an entry waits only for its own tries, and not for a clock that moved back`() {
        val queue = listOf(
            entry(NOTE, "never tried"),
            entry(NOTE, "no answer", lastAttemptAt = NOW),
            entry(NOTE, "due", retries = 1, lastAttemptAt = NOW - 1000),
            entry(NOTE, "clock", retries = 4, lastAttemptAt = NOW + 60_000),
        )
        val split = delay.split(queue, NOW)
        assertEquals(queue, split.ready)
        assertNull(split.nextAttemptAt)
    }

    @Test
    fun `a waiting entry holds later changes to the same note or tag, and no others`() {
        val waits = entry(NOTE, "$noteOne", QueueOperation.CREATE, retries = 2, lastAttemptAt = NOW)
        val tagWaits = entry(TAG, "${tagId(1)}", QueueOperation.CREATE, retries = 1, lastAttemptAt = NOW)
        val free = listOf(entry(NOTE, "$noteTwo"), link(noteTwo, tagId(2)))
        val held = listOf(entry(NOTE, "$noteOne", QueueOperation.PIN), link(noteOne, tagId(2)), link(noteTwo, tagId(1)))
        val split = delay.split(listOf(waits, tagWaits) + held + free, NOW)
        assertEquals(free, split.ready)
        assertEquals(5, split.heldCount)
        assertEquals(NOW + 1000, split.nextAttemptAt)
    }

    @Test
    fun `the delay doubles`() =
        assertEquals(listOf(0L, 5_000, 10_000, 20_000, 40_000), (0..4).map(RetryDelay()::after))
}
