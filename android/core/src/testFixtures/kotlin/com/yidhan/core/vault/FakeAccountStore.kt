package com.yidhan.core.vault

import com.yidhan.core.crypto.LowercaseUuid
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

class FakeStoreException(reason: String) : Exception(reason)

/**
 * An in-memory account that records every read and every write. [writeMetadata] merges one
 * top-level key at a time, as the real store does. As with the real one, a write that lost to
 * another since the last read changes nothing. The table's own rules are in `RecordingServer`.
 */
class FakeAccountStore(userId: LowercaseUuid, metadata: JsonObject) : AccountMetadataStore {
    enum class WriteBehaviour {
        /** The write lands. */
        APPLY,

        /** The write is refused and nothing changes. */
        FAIL,

        /** The write lands, and the caller is told it failed: a lost response. */
        APPLY_THEN_FAIL,
    }

    /** What the server holds now. Set them to act as another device, or another sign-in. */
    @get:Synchronized
    @set:Synchronized
    var userId = userId

    @get:Synchronized
    @set:Synchronized
    var metadata = metadata
        set(value) {
            field = value
            revision++
        }

    /** Moves with every write, by anyone. */
    private var revision = 1

    /** The [revision] of the last read, and whether the account was set up then. */
    private var decidedFrom: Pair<Int, Boolean>? = null

    private val recorded = mutableListOf<JsonObject>()
    private val scripted = ArrayDeque<WriteBehaviour>()
    private var hook: (Int) -> Unit = {}

    @get:Synchronized
    var readCount = 0
        private set

    /** Every patch passed to [writeMetadata], in order, whether it landed or not. */
    val writes: List<JsonObject> @Synchronized get() = recorded.toList()

    /** How the next writes behave, in order. Writes after these land. */
    @Synchronized
    fun scriptWrites(vararg behaviours: WriteBehaviour) {
        scripted.clear()
        scripted.addAll(behaviours)
    }

    /**
     * Runs before each read is answered, with the read's number from 1. It can change the
     * account, as another device would, or throw, as a dead network would.
     */
    @Synchronized
    fun beforeRead(hook: (Int) -> Unit) {
        this.hook = hook
    }

    override suspend fun readAccount(): AccountMetadata = synchronized(this) {
        readCount++
        hook(readCount)
        decidedFrom = revision to metadata.isNotEmpty()
        AccountMetadata(userId, metadata)
    }

    override suspend fun writeMetadata(patch: JsonObject) = synchronized(this) {
        recorded += patch
        val behaviour = scripted.removeFirstOrNull() ?: WriteBehaviour.APPLY
        if (behaviour == WriteBehaviour.FAIL) throw FakeStoreException("write refused")
        decidedFrom?.let { (read, wasSetUp) ->
            if (read != revision) {
                throw VaultProcedureException(if (wasSetUp) VaultProcedureException.Reason.CHANGED_ELSEWHERE else VaultProcedureException.Reason.ALREADY_SET_UP)
            }
        }
        metadata = JsonObject((metadata + patch).filterValues { it !is JsonNull })
        // The writer knows the row it wrote.
        decidedFrom = decidedFrom?.copy(first = revision)
        if (behaviour == WriteBehaviour.APPLY_THEN_FAIL) throw FakeStoreException("response lost")
    }
}
