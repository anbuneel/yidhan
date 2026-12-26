package com.yidhan.store.sync

import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.crypto.uuid
import com.yidhan.core.library.LibraryTime
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.SAVED_AT
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.QueueOperation
import com.yidhan.store.column
import com.yidhan.store.database
import com.yidhan.store.fields
import com.yidhan.store.memoryDriver
import com.yidhan.store.moveToTrash
import com.yidhan.store.restoreFromTrash
import com.yidhan.store.setPinned
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive

private val POSTGRES = DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mm:ss.SSSSSSxxx").withZone(ZoneOffset.UTC)

fun JsonObject.value(column: String) = get(column)?.jsonPrimitive?.contentOrNull

/** What a test can do to the next request of one kind. */
sealed interface Trouble {
    /** Refused, and nothing done. */
    class Refused(val status: Int, val code: String? = null, val message: String = "fake refusal") : Trouble

    data object NoConnection : Trouble

    /** Done, and the answer lost. */
    data object LostAnswer : Trouble

    /** Done, and the row not shown. */
    data object HiddenRow : Trouble

    /** Not done, and answered with no row: another request got in first. */
    data object NoRow : Trouble
}

/** One request, by the name of its function. */
data class Request(val name: String, val id: String, val body: JsonObject? = null, val ifUpdatedAt: String? = null) {
    override fun toString() = name
}

/**
 * The project's `notes`, `tags` and `note_tags` in memory, with the constraints, the cascades and
 * the `updated_at` trigger of the real ones. Every request is recorded.
 */
class FakeNoteServer(override val userId: LowercaseUuid = ownUser) : NoteWriteServer, PullServer {
    val notes = mutableMapOf<String, JsonObject>()
    val tags = mutableMapOf<String, JsonObject>()
    val links = mutableSetOf<String>()
    val requests = mutableListOf<Request>()
    private val trouble = mutableMapOf<String, ArrayDeque<Trouble>>()
    private var micros = 456L

    /** Every change to a table, by any device, as the stream sends it. A test delivers them when it likes. */
    val changes = mutableListOf<LiveEvent>()

    private fun changed(note: JsonObject) = note.also { changes += LiveEvent.NoteChanged(ServerNoteRow.read(it)) }

    private fun changedTag(tag: JsonObject) = tag.also { changes += LiveEvent.TagChanged(ServerTagRow.read(it)) }

    /** Puts a row there as another device would, with no check. */
    fun put(note: JsonObject) = changed(note).also { notes[note.value("id")!!] = it }

    fun putTag(tag: JsonObject) = changedTag(tag).also { tags[tag.value("id")!!] = it }

    fun link(noteId: LowercaseUuid, tagId: LowercaseUuid): Boolean = links.add("$noteId:$tagId").also { if (it) changes += LiveEvent.LinksChanged(noteId) }

    /** Runs before a request is answered. */
    var before: suspend (Request) -> Unit = {}

    val names get() = requests.map { it.name }

    fun script(name: String, vararg next: Trouble) {
        trouble.getOrPut(name, ::ArrayDeque) += next
    }

    /** Postgres's `now()`, a little over a millisecond after the last one. */
    fun now(): String {
        micros += 1_001
        return POSTGRES.format(Instant.ofEpochMilli(SAVED_AT).plusNanos(micros * 1000))
    }

    private suspend fun <R> answer(request: Request, noRow: () -> R, work: () -> R): R {
        synchronized(this) { requests += request }
        before(request)
        // One at a time: up to six sends run at once.
        return synchronized(this) {
            when (val next = trouble[request.name]?.removeFirstOrNull()) {
                null -> work()
                is Trouble.Refused -> fail(next.status, next.code, next.message)
                Trouble.NoConnection -> throw SyncFailureException(SyncFailure.noAnswer())
                Trouble.LostAnswer -> work().let { throw SyncFailureException(SyncFailure.noAnswer()) }
                Trouble.HiddenRow -> work().let { noRow() }
                Trouble.NoRow -> noRow()
            }
        }
    }

    private fun fail(status: Int, code: String?, message: String): Nothing = throw SyncFailureException(SyncFailure(message, status, code))

    /** A write by any device: the change, then the trigger. */
    fun update(id: LowercaseUuid, changes: JsonObject): JsonObject? {
        val old = notes[id.value] ?: return null
        val new = JsonObject(old + changes)
        val time = JsonPrimitive(now())
        val display = if (new["display_updated_at"] == old["display_updated_at"]) time else new["display_updated_at"]!!
        return JsonObject(new + mapOf("updated_at" to time, "display_updated_at" to display)).let(::put)
    }

    override suspend fun note(id: LowercaseUuid) = answer(Request("note", id.value), { null }) { notes[id.value]?.let(ServerNoteRow::read) }

    override suspend fun insertNote(row: JsonObject): ServerNoteRow? {
        val id = row.value("id")!!
        return answer(Request("insertNote", id, row), { null }) {
            if (id in notes) fail(409, "23505", "duplicate key value violates unique constraint \"notes_pkey\"")
            val time = JsonPrimitive(now())
            val defaults = mapOf("user_id" to JsonPrimitive(userId.value), "deleted_at" to JsonNull, "created_at" to time, "display_updated_at" to time, "updated_at" to time)
            put(JsonObject(defaults + row)).let(ServerNoteRow::read)
        }
    }

    override suspend fun updateNote(id: LowercaseUuid, changes: JsonObject, ifUpdatedAt: String?) =
        answer(Request("updateNote", id.value, changes, ifUpdatedAt), { null }) {
            if (ifUpdatedAt != null && notes[id.value]?.value("updated_at") != ifUpdatedAt) null else update(id, changes)?.let(ServerNoteRow::read)
        }

    override suspend fun deleteNote(id: LowercaseUuid) = answer(Request("deleteNote", id.value), {}) { remove(id) }

    fun remove(note: LowercaseUuid) {
        if (notes.remove(note.value) != null) changes += LiveEvent.NoteDeleted(note)
        if (links.removeAll { it.startsWith(note.value) }) changes += LiveEvent.LinksChanged(note)
    }

    fun removeTag(id: LowercaseUuid) {
        if (tags.remove(id.value) != null) changes += LiveEvent.TagDeleted(id)
        for (link in links.filter { it.endsWith(id.value) }) {
            links -= link
            changes += LiveEvent.LinksChanged(uuid(link.substringBefore(':')))
        }
    }

    override suspend fun tag(id: LowercaseUuid) = answer(Request("tag", id.value), { null }) { tags[id.value]?.let(ServerTagRow::read) }

    override suspend fun tagNamed(name: String) = answer(Request("tagNamed", name), { null }) {
        tags.values.firstOrNull { it.value("name") == name }?.let(ServerTagRow::read)
    }

    private fun checkName(id: String, columns: JsonObject) {
        if (tags.values.any { it.value("name") == columns.value("name") && it.value("id") != id }) {
            fail(409, "23505", "duplicate key value violates unique constraint \"tags_user_id_name_key\"")
        }
    }

    override suspend fun insertTag(row: JsonObject): ServerTagRow? {
        val id = row.value("id")!!
        return answer(Request("insertTag", id, row), { null }) {
            checkName(id, row)
            putTag(JsonObject(mapOf("created_at" to JsonPrimitive(now())) + row)).let(ServerTagRow::read)
        }
    }

    override suspend fun updateTag(id: LowercaseUuid, changes: JsonObject) = answer(Request("updateTag", id.value, changes), { null }) {
        val old = tags[id.value] ?: return@answer null
        checkName(id.value, changes)
        JsonObject(old + changes + ("updated_at" to JsonPrimitive(now()))).let(::putTag).let(ServerTagRow::read)
    }

    override suspend fun deleteTag(id: LowercaseUuid) = answer(Request("deleteTag", id.value), {}) { removeTag(id) }

    override suspend fun addTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) = answer(Request("addTagLink", "$noteId:$tagId"), {}) {
        if (noteId.value !in notes || tagId.value !in tags) fail(409, "23503", "insert violates foreign key constraint")
        if (!link(noteId, tagId)) fail(409, "23505", "duplicate key value violates unique constraint")
    }

    override suspend fun removeTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) = answer(Request("removeTagLink", "$noteId:$tagId"), {}) {
        if (links.remove("$noteId:$tagId")) changes += LiveEvent.LinksChanged(noteId)
    }

    // The reads of a pull. Their pages are the business of `SupabasePullServer`.

    private fun <R> changed(rows: Collection<JsonObject>, after: Instant?, read: (JsonObject) -> R): List<R> {
        fun JsonObject.time() = LibraryTime.parse(value("updated_at") ?: value("created_at"))!!
        return rows.filter { after == null || it.time() > after }.sortedBy { it.time() }.map(read)
    }

    override suspend fun notes(changedAfter: Instant?) =
        answer(Request("notes", "$changedAfter"), { emptyList() }) { changed(notes.values, changedAfter, ServerNoteRow::read) }

    override suspend fun noteIds() = answer(Request("noteIds", ""), { emptySet() }) { notes.keys.mapTo(mutableSetOf(), ::uuid) }

    override suspend fun tags(changedAfter: Instant?) =
        answer(Request("tags", "$changedAfter"), { emptyList() }) { changed(tags.values, changedAfter, ServerTagRow::read) }

    override suspend fun tagIds() = answer(Request("tagIds", ""), { emptySet() }) { tags.keys.mapTo(mutableSetOf(), ::uuid) }

    override suspend fun tagLinks() = answer(Request("tagLinks", ""), { emptyList() }) {
        links.map { ServerNoteTagRow(it.substringBefore(':'), it.substringAfter(':')) }
    }

    override suspend fun tagLinks(noteId: LowercaseUuid) = answer(Request("tagLinksOf", noteId.value), { emptyList() }) {
        links.filter { it.startsWith(noteId.value) }.map { ServerNoteTagRow(noteId.value, it.substringAfter(':')) }
    }
}

const val BASE = "<p>base</p>"
const val HERE = "<p>words from here</p>"
const val THERE = "<p>words from there</p>"

/** This phone, a server, and another device that writes straight to it. [phone] is for a store with a file. */
class TwoDevices(phone: LocalNoteDatabase? = null) {
    val driver by lazy(::memoryDriver)

    /** A pull stores one row at a time, so every test here also runs with its transactions apart. */
    val store = (phone ?: database(driver)).apply { pullStepNanos = 0 }
    val server = FakeNoteServer()
    private var clock = SAVED_AT

    /** This phone's clock, a second on. */
    fun now(): Long {
        clock += 1000
        return clock
    }

    suspend fun sync(with: NoteWriteServer = server): DrainResult =
        coroutineScope { drainOf(store, ServerSyncTransport(store, with, ::now), now = ::now).drain() }

    suspend fun pull(from: PullServer = server): PullResult = SyncPuller(store, from, ::now).pull()

    suspend fun fullSync(isOnline: () -> Boolean = { true }): FullSyncResult =
        coroutineScope { drainOf(store, ServerSyncTransport(store, server, ::now), isOnline = isOnline, now = ::now, pullServer = server).fullSync() }

    /** Delivers changes in order. Which of them changed something here. */
    suspend fun live(events: List<LiveEvent> = server.changes.toList().also { server.changes.clear() }, from: PullServer = server): List<Boolean> =
        events.map { SyncPuller(store, from, ::now).take(it) }

    suspend fun resolve(choice: ConflictChoice, shown: ConflictPreview = preview()): ConflictResult =
        coroutineScope { drainOf(store, ServerSyncTransport(store, server, ::now), now = ::now).resolveConflict(shown, choice, held) }

    /** The keys every note here is sealed with. */
    val held get() = HeldKeys(fakeKey(), ownUser)

    fun preview(id: LowercaseUuid = noteOne) = checkNotNull(store.conflictPreview(id, held))

    /** The text of every other note here. */
    fun copies(): List<NoteText> = driver.column("SELECT id FROM notes WHERE id <> '$noteOne' ORDER BY createdAt").map { uuid(it!!) }
        .map { store.note(it)!!.fields.opened(it) }

    fun create(html: String = BASE, id: LowercaseUuid = noteOne) = store.apply(fakeWrite("t", html, id, isNew = true, at = now()))

    fun edit(html: String = HERE, id: LowercaseUuid = noteOne) = store.apply(fakeWrite("t", html, id, at = now()))

    suspend fun synced(id: LowercaseUuid = noteOne) {
        create(id = id)
        sync()
        server.requests.clear()
        server.changes.clear()
    }

    /** The encrypted columns of [html], as any device sends them. */
    fun sealed(html: String, id: LowercaseUuid = noteOne) = fakeWrite("t", html, id).encrypted.let {
        JsonObject(
            mapOf(
                "encrypted_payload" to JsonPrimitive(it.ciphertext), "encryption_iv" to JsonPrimitive(it.iv),
                "encryption_version" to JsonPrimitive(it.version), "content_hash" to JsonPrimitive(it.contentHash),
            ),
        )
    }

    fun otherDeviceWrites(html: String = THERE, id: LowercaseUuid = noteOne) = server.update(id, sealed(html, id))

    fun otherDeviceSets(column: String, value: JsonPrimitive, id: LowercaseUuid = noteOne) = server.update(id, JsonObject(mapOf(column to value)))

    /** A note another device made. [columns] go over the usual ones. */
    fun otherDeviceMakes(html: String = THERE, id: LowercaseUuid = noteTwo, vararg columns: Pair<String, String?>): JsonObject {
        val time = JsonPrimitive(server.now())
        val row = mapOf(
            "id" to JsonPrimitive(id.value), "user_id" to JsonPrimitive(server.userId.value), "title" to JsonPrimitive(""),
            "content" to JsonPrimitive(""), "pinned" to JsonPrimitive(false), "deleted_at" to JsonNull,
            "created_at" to time, "display_updated_at" to time, "updated_at" to time,
        ) + sealed(html, id) + columns.associate { (name, value) -> name to JsonPrimitive(value) }
        return server.put(JsonObject(row))
    }

    /** A tag another device made, or changed. */
    fun otherDeviceSetsTag(id: LowercaseUuid, name: String, color: String? = "gold") {
        val time = JsonPrimitive(server.now())
        server.putTag(
            JsonObject(mapOf("id" to JsonPrimitive(id.value), "name" to JsonPrimitive(name), "color" to JsonPrimitive(color), "created_at" to time, "updated_at" to time)),
        )
    }

    fun otherDeviceLinks(note: LowercaseUuid, tag: LowercaseUuid) = check(server.link(note, tag))

    fun otherDeviceTrashes() = otherDeviceSets("deleted_at", JsonPrimitive(server.now()))

    /** Edited on both devices, and found by a sync. */
    suspend fun inConflict() {
        synced()
        edit()
        otherDeviceWrites()
        check(sync().conflicts == 1)
        server.requests.clear()
        server.changes.clear()
    }

    val local get() = checkNotNull(store.note(noteOne))
    val row get() = server.notes.getValue(noteOne.value)
    val localText get() = StoredNoteFields(encryptedPayload = local.encryptedPayload, encryptionIv = local.encryptionIv).opened().content
    val serverText get() = StoredNoteFields(encryptedPayload = row.value("encrypted_payload"), encryptionIv = row.value("encryption_iv")).opened().content
}

/** A change that touches no words, and whether the note starts in the trash. Each leaves the note out of it. */
class MetadataChange(val name: String, val startsInTrash: Boolean, val make: LocalNoteDatabase.(at: () -> Long) -> Unit) {
    override fun toString() = name
}

val METADATA_CHANGES = listOf(
    MetadataChange("pinned", false) { setPinned(noteOne, true, it()) },
    MetadataChange("restored", true) { restoreFromTrash(noteOne, it()) },
    MetadataChange("trashed and restored", false) {
        moveToTrash(noteOne, it())
        restoreFromTrash(noteOne, it())
    },
)

val TRASHED = MetadataChange("trashed", false) { moveToTrash(noteOne, it()) }

fun LocalNoteDatabase.queuedOperations(): List<QueueOperation> = queueEntries().map { it.operation }
