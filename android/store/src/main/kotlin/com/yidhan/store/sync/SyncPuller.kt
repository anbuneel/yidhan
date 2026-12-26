package com.yidhan.store.sync

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import java.time.Instant
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/** One read a pull could not finish. */
data class PullError(
    val read: Read,
    val message: String,
    /** The server was not reached. */
    val noAnswer: Boolean = false,
) {
    enum class Read { NOTES, NOTE_IDS, TAGS, TAG_IDS, TAG_LINKS }
}

/** What one pull did (`PullResult` in `syncEngine.ts`). */
data class PullResult(
    val pulledNotes: Int = 0,
    val deletedNotes: Int = 0,
    val pulledTags: Int = 0,
    val deletedTags: Int = 0,
    val addedLinks: Int = 0,
    val removedLinks: Int = 0,
    /** For the app's own use, never a log. */
    val errors: List<PullError> = emptyList(),
    /**
     * The server sent a note that is not encrypted, does not read, or is another user's, and
     * nothing at all was stored or deleted. That is a data incident, not a passing failure.
     */
    val refused: Boolean = false,
)

/** Everything one pull read, checked. A null part was not read whole, and changes nothing. */
internal class PulledRows(
    /** The oldest change first. */
    val notes: List<ServerVersion>?,
    val noteIds: Set<LowercaseUuid>?,
    val tags: List<PulledTag>?,
    val tagIds: Set<LowercaseUuid>?,
    /** Each as `<noteId>:<tagId>`. */
    val links: Set<String>?,
    /** The notes and tags are all there are, and not only those changed since the last pull. */
    fromTheStart: Boolean,
) {
    /** One page that failed, on any of the three lists, and nothing is deleted on any. */
    val mayDelete = noteIds != null && tagIds != null && links != null

    val isWholeLibrary = fromTheStart && mayDelete && notes != null && tags != null
}

/** A tag's row on the server, checked. */
internal class PulledTag(row: ServerTagRow) {
    val id: LowercaseUuid = LowercaseUuid.parse(row.id) ?: refuse("Server tag id is not a UUID")
    val name: String = row.name.ifEmpty { refuse("Server tag $id has no name") }
    val color: String = row.knownColor
    val serverTime: Long = row.serverTime
    val createdAt: Long = millis(row.createdAt ?: refuse("Server tag $id has no created_at"))
}

/**
 * Brings the server's changes to this device (`doPullRemoteChanges` in
 * `src/services/syncEngine.ts`, `reconcileNoteTags` in `noteTagSync.ts`, `SyncPuller.swift`). The
 * rules are in `client-contract.md`, "Pulls".
 *
 * It reads the notes changed since the last pull, every note id, the same two for the tags, and
 * every link of a note to a tag. Then it stores the lot, in short steps. The links are read on
 * every pull, also when nothing else changed: their table has no time to ask by.
 *
 * It reads ciphertext only, needs no key, and never queues a change.
 */
internal class SyncPuller(
    private val store: LocalNoteDatabase,
    private val server: PullServer,
    private val now: () -> Long = System::currentTimeMillis,
) {
    /** Throws [LocalStoreException] when the store takes no writes. Cancelled before it stores, it has changed nothing. */
    suspend fun pull(): PullResult = forItsUser { read() }

    private suspend fun <R> forItsUser(body: suspend () -> R): R = try {
        store.checkWritable(server.userId)
        body()
    } catch (_: VaultProcedureException) {
        // Someone else has signed in.
        throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
    }

    /**
     * Stores one change that came live, by the rules of a pull. True when something here changed.
     *
     * A row that is unsafe or does not read, and a read that fails, change nothing: the next pull
     * reads the same rows, and says so. Otherwise it throws as [pull] does.
     */
    suspend fun take(event: LiveEvent): Boolean = try {
        forItsUser {
            when (event) {
                LiveEvent.Opened -> false
                is LiveEvent.NoteChanged ->
                    !isKnown(event.row) && whole(event.row)?.let { store.takeLiveNote(checked(it), now()) } ?: false
                is LiveEvent.NoteDeleted -> store.takeLiveDelete(event.id, now())
                is LiveEvent.TagChanged -> store.takeLiveTag(PulledTag(event.row))
                is LiveEvent.TagDeleted -> store.takeLiveTagDelete(event.id)
                // One can come before its note does. The next pull brings the link.
                is LiveEvent.LinksChanged -> store.note(event.noteId) != null &&
                    store.takeLiveLinks(event.noteId, server.tagLinks(event.noteId).mapTo(mutableSetOf(), ::linkId), now())
            }
        }
    } catch (_: SyncFailureException) {
        false
    }

    /** An echo. Seen before [whole], which would ask the server for each pin of a long note. */
    private fun isKnown(row: ServerNoteRow) = row.updatedAt != null && row.updatedAt == store.note(row.id)?.serverUpdatedAtRaw

    /** The row, or the server's when its ciphertext was left out. Null when the note is gone by now. */
    private suspend fun whole(row: ServerNoteRow): ServerNoteRow? =
        if (row.fields.run { encryptedPayload == null || encryptionIv == null || contentHash == null }) server.note(row.id) else row

    private suspend fun read(): PullResult {
        val errors = mutableListOf<PullError>()
        suspend fun <R> read(name: PullError.Read, body: suspend () -> R): R? = try {
            body()
        } catch (error: SyncFailureException) {
            errors += PullError(name, error.failure.lastError, error.failure.noAnswer)
            null
        }

        // The web's hydration (`hydrateFromServer`) is a pull that reads everything. It is safe with
        // changes waiting, where the web's has to wait: what is unsent here is kept.
        val fromTheStart = !store.hasWholeLibrary()
        fun since(cursor: Long?) = cursor?.takeUnless { fromTheStart }?.let(Instant::ofEpochMilli)

        // The notes before their ids: a note made in between is then in the ids and not missed.
        val notes = read(PullError.Read.NOTES) { server.notes(since(store.notesCursor())) }
        val noteIds = read(PullError.Read.NOTE_IDS) { server.noteIds() }
        val tags = read(PullError.Read.TAGS) { server.tags(since(store.tagsCursor())).map(::PulledTag) }
        val tagIds = read(PullError.Read.TAG_IDS) { server.tagIds() }
        val links = read(PullError.Read.TAG_LINKS) { server.tagLinks().mapTo(mutableSetOf(), ::linkId) }

        val checked = try {
            notes?.map(::checked)
        } catch (error: SyncFailureException) {
            store.setRefused(now())
            return PullResult(errors = errors + PullError(PullError.Read.NOTES, error.failure.lastError), refused = true)
        }
        currentCoroutineContext().ensureActive()
        return store.applyPull(PulledRows(checked, noteIds, tags, tagIds, links, fromTheStart), now()).copy(errors = errors)
    }

    private fun checked(row: ServerNoteRow): ServerVersion {
        if (row.userId != null && LowercaseUuid.parse(row.userId!!) != store.userId) refuse("Refusing to store another user's note ${row.id}")
        return ServerVersion(row)
    }

    private fun linkId(row: ServerNoteTagRow): String {
        val (note, tag) = listOf(row.noteId, row.tagId).map { LowercaseUuid.parse(it) ?: refuse("Server tag link is not two UUIDs") }
        return "$note:$tag"
    }
}
