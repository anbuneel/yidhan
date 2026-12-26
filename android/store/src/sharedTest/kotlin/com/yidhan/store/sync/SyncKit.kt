package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.uuid
import com.yidhan.core.store.SAVED_AT
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SyncFailure
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.QueueEntry
import com.yidhan.store.QueueOperation
import kotlinx.coroutines.CoroutineScope
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// Shared by the queue and drain tests. Every id is made up.

const val HOUR = 60 * 60 * 1000L

fun tagId(number: Int) = uuid("f0e1d2c3-cccc-4bbb-8ccc-%012d".format(number))

private fun payload(vararg fields: Pair<String, Any>) =
    JsonObject(fields.associate { (name, value) -> name to if (value is Boolean) JsonPrimitive(value) else JsonPrimitive("$value") })

/** Each queues a change and returns its entry. */
internal fun LocalNoteDatabase.queued(operation: QueueOperation, entity: QueuedEntity, payload: JsonObject = payload(), at: Long = SAVED_AT): QueueEntry {
    enqueue(operation, entity, payload, at)
    return queueEntries().last()
}

fun LocalNoteDatabase.tagCreate(id: LowercaseUuid = tagId(1), at: Long = SAVED_AT) =
    queued(QueueOperation.CREATE, QueuedEntity.Tag(id), payload("name" to "Fake", "color" to "gold"), at)

fun LocalNoteDatabase.pin(id: LowercaseUuid = noteOne, pinned: Boolean = true, at: Long = SAVED_AT) =
    queued(QueueOperation.PIN, QueuedEntity.Note(id), payload("pinned" to pinned), at)

fun LocalNoteDatabase.fade(id: LowercaseUuid = noteOne) = queued(QueueOperation.SOFT_DELETE, QueuedEntity.Note(id))

fun LocalNoteDatabase.addTag(note: LowercaseUuid = noteOne, tag: LowercaseUuid = tagId(1)) =
    queued(QueueOperation.ADD_TAG, QueuedEntity.NoteTag(note, tag), payload("noteId" to note, "tagId" to tag))

fun failed(status: Int? = null, code: String? = null, message: String = "fake failure") = SendOutcome.Failed(SyncFailure(message, status, code))

val QueueEntry.key get() = "${operation.stored} $entityId"

/** A server that is not there. It records each send and answers with [respond], which gets the entry and which send of it this is. */
class FakeTransport(
    override val userId: LowercaseUuid = ownUser,
    private val respond: suspend (entry: QueueEntry, attempt: Int) -> SendOutcome = { _, _ -> SendOutcome.Processed },
) : SyncTransport {
    private val sends = mutableListOf<QueueEntry>()
    private val log = mutableListOf<String>()
    private var inFlight = 0

    val sent: List<QueueEntry> @Synchronized get() = sends.toList()
    val sentIds get() = sent.map { it.clientMutationId }

    /** `start` and `end` of each send, in order. */
    val events: List<String> @Synchronized get() = log.toList()
    var mostAtOnce = 0
        private set

    override suspend fun send(entry: QueueEntry): SendOutcome {
        val attempt = synchronized(this) {
            sends += entry
            log += "start ${entry.key}"
            mostAtOnce = maxOf(mostAtOnce, ++inFlight)
            sends.count { it.id == entry.id }
        }
        try {
            return respond(entry, attempt)
        } finally {
            synchronized(this) {
                inFlight--
                log += "end ${entry.key}"
            }
        }
    }
}

/** An engine with no retry delay unless a test asks for one. Only a full sync pulls. */
internal fun CoroutineScope.drainOf(
    store: LocalNoteDatabase,
    transport: SyncTransport,
    pause: SyncPause = SyncPause(),
    isOnline: () -> Boolean = { true },
    delay: RetryDelay = RetryDelay(firstMillis = 0),
    now: () -> Long = { SAVED_AT },
    pullServer: PullServer = FakeNoteServer(transport.userId),
) = SyncEngine(store, SyncPuller(store, pullServer, now), SyncDrain(store, transport, isOnline, now, delay), this, pause, isOnline, now)
