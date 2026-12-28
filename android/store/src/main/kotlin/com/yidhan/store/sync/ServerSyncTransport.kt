package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.sync.ClientOutdatedException
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.QueueEntityType
import com.yidhan.store.QueueEntry
import com.yidhan.store.QueueOperation
import com.yidhan.store.QueueStatus
import com.yidhan.store.StoredNoteRow
import com.yidhan.store.sync.ServerVersion.Metadata
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.jsonObject

/**
 * Sends one queued change and writes down what the server confirmed (`processNoteOperation`,
 * `processTagOperation` and `processNoteTagOperation` in `src/services/syncEngine.ts`,
 * `ServerSyncTransport.swift`). The rules are in `client-contract.md`, "Writes".
 *
 * Any answer can be lost, so every send can be repeated: a create looks for its row first, an
 * update writes only over the version it has compared, and a delete of nothing is done.
 */
class ServerSyncTransport internal constructor(
    private val store: LocalNoteDatabase,
    private val server: NoteWriteServer,
    private val now: () -> Long = System::currentTimeMillis,
    private val clientVersionGate: ClientVersionGate = ClientVersionGate(),
) : SyncTransport {
    constructor(
        store: LocalNoteDatabase,
        server: NoteWriteServer,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
    ) : this(store, server, System::currentTimeMillis, clientVersionGate)

    /** The drain compares it with the store's user before every send. */
    override val userId get() = server.userId

    override suspend fun send(entry: QueueEntry): SendOutcome = try {
        clientVersionGate.checkSendable()
        when (entry.entityType) {
            QueueEntityType.NOTE -> sendNote(entry, entry.uuids().single())
            QueueEntityType.TAG -> sendTag(entry, entry.uuids().single())
            QueueEntityType.NOTE_TAG -> sendLink(entry, entry.uuids())
        }
    } catch (known: SyncFailureException) {
        SendOutcome.Failed(known.failure)
    } catch (_: VaultProcedureException) {
        // Someone else has signed in. The change stays as it is, for its own user.
        throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
    } catch (forTheDrain: Exception) {
        when (forTheDrain) {
            is CancellationException, is ClientOutdatedException, is IOException, is LocalStoreException, is SessionEndedException -> throw forTheDrain
            // The disk failed, and the server may have the change by now. Send it again.
            else -> SendOutcome.Failed(SyncFailure(forTheDrain.javaClass.simpleName, askedToRetry = true))
        }
    }

    // Notes

    private suspend fun sendNote(entry: QueueEntry, id: LowercaseUuid): SendOutcome = when (entry.operation) {
        QueueOperation.CREATE -> create(entry, id)
        QueueOperation.UPDATE -> update(entry, id)
        QueueOperation.PIN -> patch(entry, id, Metadata.PINNED, entry.json()["pinned"].takeIf { it.boolean != null })
        QueueOperation.SOFT_DELETE -> patch(entry, id, Metadata.DELETED_AT, entry.json()["deletedAt"].takeIf { it.text != null })
        QueueOperation.RESTORE -> patch(entry, id, Metadata.DELETED_AT, JsonNull)
        QueueOperation.DELETE -> server.deleteNote(id).let { SendOutcome.Processed }
        QueueOperation.ADD_TAG, QueueOperation.REMOVE_TAG -> refuse("Unsupported change to a note")
    }

    private suspend fun version(id: LowercaseUuid): ServerVersion? = server.note(id)?.let(::ServerVersion)

    private fun conflict(id: LowercaseUuid, version: ServerVersion?): SendOutcome {
        store.markInConflict(id, version, now())
        return SendOutcome.Conflict
    }

    private suspend fun create(entry: QueueEntry, id: LowercaseUuid): SendOutcome {
        val words = entry.words()
        version(id)?.let { return settleCreated(id, words.hash, it) }
        val local = store.note(id)
        // Another device deleted it for good. The reader decides whether it comes back.
        if (local != null && local.isInConflict) return conflict(id, null)
        // Never updated_at. The server sets it to now, or a note with an old date would be behind
        // every other device's pull.
        val dates = local?.let { mapOf("created_at" to time(it.createdAt), "display_updated_at" to time(it.updatedAt)) }.orEmpty()
        val row = insert(id, words + dates + ("pinned" to JsonPrimitive(entry.json()["pinned"].boolean ?: false)))
        if (row == null) {
            // Row-level security can hide the row it wrote.
            return settleCreated(id, words.hash, version(id) ?: retry("Created note $id did not appear on the server"))
        }
        store.markNoteSynced(id, row)
        return SendOutcome.Processed
    }

    /** The note is there: created before, and its answer was lost. Another device can have written since. */
    private fun settleCreated(id: LowercaseUuid, sent: String?, version: ServerVersion): SendOutcome {
        val local = store.note(id)
        val hash = version.words.contentHash
        val isUnseen = when {
            local == null -> false
            // The change that found the conflict has left the queue, so nothing would send these words.
            local.isInConflict -> hash != local.contentHash
            else -> hash != sent && version.holdsOtherWork(local)
        }
        if (isUnseen) return conflict(id, version)
        store.markNoteSynced(id, version)
        return SendOutcome.Processed
    }

    private suspend fun update(entry: QueueEntry, id: LowercaseUuid): SendOutcome {
        // Deleted here: nothing is left to send.
        val local = store.note(id) ?: return SendOutcome.Processed
        val words = entry.words()
        // A read that fails throws. It never leads to a write.
        val found = version(id) ?: return rebuild(id, words)
        val changedThere = mutableSetOf<Metadata>()

        // A note in conflict is always compared: its sync time can be missing.
        val compares = local.isInConflict || local.lastSyncedAt != null
        if (compares && found.hasMovedSince(local)) {
            if (found.holdsOtherWork(local)) {
                if (!local.hasNoOwnWords) return conflict(id, found)
                store.takeServerRow(id, entry, found, now())
                return SendOutcome.Processed
            }
            if (found.pinned != local.pinned && Metadata.PINNED.column !in words) changedThere += Metadata.PINNED
        }

        store.markSent(id, words.hash)
        // Only over the version compared above. By id alone, a write from another device between
        // the read and this one would be replaced with no conflict.
        var base = found.takeIf { compares }
        var changes = words
        repeat(2) {
            server.updateNote(id, changes, base?.updatedAt)?.let { row ->
                store.markUpdated(id, entry, ServerVersion(row), changedThere)
                return SendOutcome.Processed
            }
            // No row: it has moved, it is gone, or it was written and not shown.
            val from = base ?: return rebuild(id, words)
            val current = version(id) ?: return rebuild(id, words)
            if (current.updatedAt == from.updatedAt) retry("Note $id was unchanged on the server but the write matched no row")
            if (current.words.contentHash !in setOf(words.hash, from.words.contentHash)) return conflict(id, current)
            // Only metadata moved. Once more over the newer version, without what changed there.
            changedThere += Metadata.entries.filter { it.differs(current, from) }
            changes = JsonObject(changes - changedThere.map { it.column }.toSet())
            base = current
        }
        retry("Note $id kept changing on the server during the write")
    }

    /** A pin, trash or restore: one column, whoever wrote last. */
    private suspend fun patch(entry: QueueEntry, id: LowercaseUuid, field: Metadata, value: JsonElement?): SendOutcome {
        val change = JsonObject(mapOf(field.column to (value ?: refuse("Malformed ${entry.operation.stored} for $id"))))
        val row = server.updateNote(id, change) ?: return rebuild(id, change)
        store.takeServerRow(id, entry, ServerVersion(row), now())
        return SendOutcome.Processed
    }

    /**
     * Puts back a note the server has lost, from the row here with [changes] over it
     * (`reinsertNoteFromLocalRecord`). Most often its create failed. A note another device deleted
     * for good comes back too, unless that is a conflict: it is still here, and could never sync.
     */
    private suspend fun rebuild(id: LowercaseUuid, changes: JsonObject): SendOutcome {
        // A write can land and not show its row. Never insert over a note that is there.
        if (server.note(id) != null) retry("Note $id exists on the server but the write returned no row")
        val local = store.note(id) ?: return SendOutcome.Processed
        if (local.isInConflict) return conflict(id, null)
        val columns = JsonObject(local.columns() + changes)
        store.requeueLinks(id, now())
        store.markSent(id, columns.hash)
        val row = insert(id, columns) ?: version(id) ?: retry("Rebuilt note $id did not appear on the server")
        store.markRebuilt(id, row)
        return SendOutcome.Processed
    }

    private suspend fun insert(id: LowercaseUuid, columns: Map<String, JsonElement>): ServerVersion? = try {
        server.insertNote(JsonObject(mapOf("id" to JsonPrimitive(id.value)) + columns))?.let(::ServerVersion)
    } catch (error: SyncFailureException) {
        if (error.failure.code != DUPLICATE_KEY) throw error
        retry("Note $id appeared on the server while it was being created")
    }

    // Tags

    private suspend fun sendTag(entry: QueueEntry, id: LowercaseUuid): SendOutcome {
        when (entry.operation) {
            QueueOperation.CREATE -> createTag(entry, id)
            QueueOperation.UPDATE -> updateTag(entry, id)
            QueueOperation.DELETE -> server.deleteTag(id)
            else -> refuse("Unsupported change to a tag")
        }
        return SendOutcome.Processed
    }

    private suspend fun createTag(entry: QueueEntry, id: LowercaseUuid) {
        // By the name it has now. The first one can be another device's, and the tag would become
        // that one with the rename lost.
        val columns = store.tag(id)?.let { tagColumns(it.name, it.color) } ?: entry.tagColumns()
        val row = server.tag(id) ?: try {
            // The web deletes its tag when no row comes back. Look first.
            server.insertTag(JsonObject(mapOf("id" to JsonPrimitive(id.value)) + columns)) ?: server.tag(id)
                ?: retry("Created tag $id did not appear on the server")
        } catch (error: SyncFailureException) {
            val holder = holderOfName(error, id, columns)
            if (LowercaseUuid.parse(holder.id) != id) return store.adoptTag(id, holder, now())
            holder
        }
        store.markTagSynced(id, entry, row)
    }

    private suspend fun updateTag(entry: QueueEntry, id: LowercaseUuid) {
        val columns = entry.tagColumns()
        val row = try {
            server.updateTag(id, columns)
        } catch (error: SyncFailureException) {
            holderOfName(error, id, columns)
            // Another device's tag has the name. Only the reader can choose another.
            throw error
        }
        if (row != null) return store.markTagSynced(id, entry, row)
        if (server.tag(id) != null) retry("Tag $id exists on the server but the update returned no row")
        // Another device deleted it.
        store.removeTagHere(id)
    }

    /**
     * The tag that has the name a write was refused for, when that tag is another device's to
     * keep. Rethrows any other [error].
     *
     * It can also be a tag this device has renamed or deleted. A create goes before those, so the
     * name is not free yet: then this change waits for that one.
     */
    private suspend fun holderOfName(error: SyncFailureException, id: LowercaseUuid, columns: JsonObject): ServerTagRow {
        if (error.failure.code != DUPLICATE_KEY) throw error
        val name = columns.getValue("name").text!!
        val holder = server.tagNamed(name) ?: retry("Tag $id clashed, but no tag has its name now")
        val holderId = LowercaseUuid.parse(holder.id) ?: refuse("Server tag id is not a UUID")
        if (holderId == id) return holder
        when (store.waitingNameChange(holderId)) {
            QueueStatus.PENDING -> retry("Tag $id waits for the change to tag $holderId, which can free its name")
            // That one goes only after Retry, which sends both.
            QueueStatus.BLOCKED -> refuse("Tag $id waits for the blocked change to tag $holderId, which can free its name")
            null -> Unit
        }
        // The change can have been sent after the server refused this one.
        val here = store.tag(holderId)
        val isFree = if (here != null) here.name != name else server.tagNamed(name)?.id != holder.id
        if (isFree) retry("Tag $id waits: tag $holderId no longer has its name")
        return holder
    }

    // Links

    /** The drain takes a link that is there as done, and one ahead of its note or tag as early. */
    private suspend fun sendLink(entry: QueueEntry, ids: List<LowercaseUuid>): SendOutcome {
        val (noteId, tagId) = ids
        when (entry.operation) {
            QueueOperation.ADD_TAG -> server.addTagLink(noteId, tagId)
            QueueOperation.REMOVE_TAG -> server.removeTagLink(noteId, tagId)
            else -> refuse("Unsupported change to a tag link")
        }
        return SendOutcome.Processed
    }
}

/** The note's id, the tag's, or a link's two. */
private fun QueueEntry.uuids(): List<LowercaseUuid> = entityId.split(":")
    .map { LowercaseUuid.parse(it) ?: refuse("Malformed id in the queue") }
    .also { if (it.size != (if (entityType == QueueEntityType.NOTE_TAG) 2 else 1)) refuse("Malformed id in the queue") }

private fun QueueEntry.json(): JsonObject = Json.parseToJsonElement(payload).jsonObject

private val JsonElement?.text get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content
private val JsonElement?.boolean get() = (this as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull

private fun time(millis: Long) = JsonPrimitive(isoTime(millis))

private val JsonObject.hash get() = getValue("content_hash").text!!

private val NOTE_COLUMNS = setOf("title", "content", "encrypted_payload", "encryption_iv", "encryption_version", "content_hash")

/**
 * The encrypted columns of a create or an update (`requireEncryptedQueuePayload`), and the
 * metadata an update may carry. Refused when there is text in it, or a field is missing.
 */
private fun QueueEntry.words(): JsonObject {
    val json = json()
    val isEncrypted = json["title"].text == "" && json["content"].text == "" &&
        listOf("encrypted_payload", "encryption_iv", "content_hash").none { json[it].text.isNullOrEmpty() } &&
        json["encryption_version"] == JsonPrimitive(NoteCipher.ENCRYPTION_VERSION)
    if (!isEncrypted) refuse("Refusing ${operation.stored} sync for unsafe plaintext note $entityId")
    return JsonObject(json.filterKeys { name -> name in NOTE_COLUMNS || Metadata.entries.any { it.column == name } })
}

private fun QueueEntry.tagColumns(): JsonObject {
    val (name, color) = listOf("name", "color").map { json()[it].text ?: refuse("Malformed tag in the queue") }
    return tagColumns(name, color)
}

private fun tagColumns(name: String, color: String) = JsonObject(mapOf("name" to JsonPrimitive(name), "color" to JsonPrimitive(color)))

/** The whole row, for an insert. */
private fun StoredNoteRow.columns() = mapOf(
    "title" to JsonPrimitive(""),
    "content" to JsonPrimitive(""),
    "encrypted_payload" to JsonPrimitive(encryptedPayload),
    "encryption_iv" to JsonPrimitive(encryptionIv),
    "encryption_version" to JsonPrimitive(encryptionVersion),
    "content_hash" to JsonPrimitive(contentHash),
    "pinned" to JsonPrimitive(pinned),
    "deleted_at" to (deletedAt?.let(::time) ?: JsonNull),
    "created_at" to time(createdAt),
    "display_updated_at" to time(updatedAt),
)
