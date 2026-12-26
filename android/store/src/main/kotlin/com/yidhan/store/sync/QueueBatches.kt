package com.yidhan.store.sync

import com.yidhan.store.QueueEntityType
import com.yidhan.store.WaitingEntry

private val WaitingEntry.isLink get() = entityType == QueueEntityType.NOTE_TAG

/** A link's id can never equal a note's, so the type is there for a note and a tag with one id. */
private val WaitingEntry.key get() = key(entityType, entityId)

private fun key(type: QueueEntityType, id: String) = "${type.stored}:$id"

/**
 * Splits the queue into batches (`buildQueueBatches`). Batches go one after another; the entries
 * of one go together. A batch ends:
 *
 * - between notes or tags and tag links, because the server refuses a link whose note or tag it
 *   does not have yet;
 * - when an entity comes up again, because two writes to one note must not cross.
 */
internal fun buildQueueBatches(queue: List<WaitingEntry>): List<List<WaitingEntry>> {
    val batches = mutableListOf<MutableList<WaitingEntry>>()
    val keys = mutableSetOf<String>()
    for (entry in queue) {
        val current = batches.lastOrNull()
        if (current == null || current.last().isLink != entry.isLink || entry.key in keys) {
            batches += mutableListOf(entry)
            keys.clear()
        } else {
            current += entry
        }
        keys += entry.key
    }
    return batches
}

/**
 * How long a failed change waits before the next try. The web has no delay; the iPhone has this
 * one. Without it, a few runs in a row while the server is busy would use up all the tries of
 * every waiting change.
 *
 * It doubles: 5, 10, 20 and 40 seconds, then the change is blocked.
 */
internal class RetryDelay(private val firstMillis: Long = 5_000) {
    fun after(retryCount: Int): Long = if (retryCount <= 0) 0 else firstMillis shl minOf(retryCount - 1, MAX_SYNC_RETRIES)

    /** When [entry] may go again, or null when it need not wait. A last try in the future means the clock moved back. */
    private fun dueAt(entry: WaitingEntry, now: Long): Long? {
        val last = entry.lastAttemptAt?.takeIf { it <= now } ?: return null
        return (last + after(entry.retryCount.toInt())).takeIf { it > now }
    }

    class Split(val ready: List<WaitingEntry>, val heldCount: Int, val nextAttemptAt: Long?)

    /**
     * Takes out the entries whose delay is not over, and every later one for the same note or
     * tag, its links too, so that nothing goes out of order.
     */
    fun split(queue: List<WaitingEntry>, now: Long): Split {
        val held = mutableSetOf<String>()
        var next: Long? = null
        val ready = queue.filter { entry ->
            val due = dueAt(entry, now)
            val waits = due != null || touched(entry).any { it in held }
            if (waits) held += entry.key
            if (due != null) next = minOf(next ?: due, due)
            !waits
        }
        return Split(ready, queue.size - ready.size, next)
    }

    private fun touched(entry: WaitingEntry): List<String> {
        if (!entry.isLink) return listOf(entry.key)
        val (noteId, tagId) = entry.entityId.split(":")
        return listOf(entry.key, key(QueueEntityType.NOTE, noteId), key(QueueEntityType.TAG, tagId))
    }
}
