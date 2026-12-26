package com.yidhan.app.library

import android.content.Context
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.session.signInAndUnlock
import com.yidhan.app.session.testSession
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.library.toJson
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.webAccount
import com.yidhan.store.LocalNoteDatabase
import java.io.File
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.robolectric.Shadows.shadowOf

/** One user's notes on a server in memory, with no tags. */
class MemoryServer(override val userId: LowercaseUuid) : PullServer, NoteWriteServer {
    val notes = ConcurrentHashMap<LowercaseUuid, ServerNoteRow>()

    /** Every write, as `insert` or `update` and the note's id. */
    val writes = mutableListOf<String>()

    @Volatile
    var isDown = false

    /** Every request waits for it. */
    @Volatile
    var holding: CompletableDeferred<Unit>? = null
    private var clock = Instant.parse("2026-01-01T00:00:00.123456Z")

    @Synchronized
    fun now(): String {
        clock = clock.plusSeconds(1)
        return clock.toString()
    }

    /** Puts a row there as another device would. */
    fun put(row: ServerNoteRow) {
        notes[row.id] = row.copy(updatedAt = now())
    }

    private suspend fun <R> answer(body: () -> R): R {
        holding?.await()
        if (isDown) throw SyncFailureException(SyncFailure.noAnswer())
        return synchronized(this, body)
    }

    override suspend fun notes(changedAfter: Instant?) = answer {
        notes.values.filter { changedAfter == null || Instant.parse(it.updatedAt) > changedAfter }.sortedBy { it.updatedAt }
    }

    override suspend fun noteIds() = answer { notes.keys.toSet() }
    override suspend fun tags(changedAfter: Instant?) = answer { emptyList<ServerTagRow>() }
    override suspend fun tagIds() = answer { emptySet<LowercaseUuid>() }
    override suspend fun tagLinks() = answer { emptyList<ServerNoteTagRow>() }
    override suspend fun tagLinks(noteId: LowercaseUuid) = tagLinks()
    override suspend fun note(id: LowercaseUuid) = answer { notes[id] }

    override suspend fun insertNote(row: JsonObject) = answer {
        val made = ServerNoteRow.read(JsonObject(mapOf("user_id" to JsonPrimitive(userId.value), "updated_at" to JsonPrimitive(now())) + row))
        writes += "insert ${made.id}"
        made.also { notes[it.id] = it }
    }

    override suspend fun updateNote(id: LowercaseUuid, changes: JsonObject, ifUpdatedAt: String?) = answer {
        val old = notes[id]?.takeIf { ifUpdatedAt == null || it.updatedAt == ifUpdatedAt } ?: return@answer null
        writes += "update $id"
        ServerNoteRow.read(JsonObject(old.toJson() + changes + ("updated_at" to JsonPrimitive(now())))).also { notes[id] = it }
    }

    override suspend fun deleteNote(id: LowercaseUuid) = answer { notes.remove(id); Unit }
    override suspend fun tag(id: LowercaseUuid): ServerTagRow? = null
    override suspend fun tagNamed(name: String): ServerTagRow? = null
    override suspend fun insertTag(row: JsonObject): ServerTagRow? = null
    override suspend fun updateTag(id: LowercaseUuid, changes: JsonObject): ServerTagRow? = null
    override suspend fun deleteTag(id: LowercaseUuid) = Unit
    override suspend fun addTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) = Unit
    override suspend fun removeTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) = Unit
}

/** The app's session, library and store over a [MemoryServer], for one account in memory. */
class EditingApp(mayEdit: Boolean = true) {
    val account: AccountVector = webAccount("migrated")
    val rows = LibraryRows(account)
    val server = MemoryServer(account.userId)
    val context: Context = ApplicationProvider.getApplicationContext()
    val scope = CoroutineScope(Dispatchers.Main.immediate)
    var schema: SchemaVersionRead = SchemaVersionRead.Version(1)
    var schemaReads = 0

    /** Reads of the server's notes the old way, for an account that may not edit. */
    var serverReads = 0
    val session = testSession(account, scope) { 5.seconds }
    val notes = SyncedNotes(
        context, session.keyHolder, TestAccountSetting(account.userId.takeIf { mayEdit }), scope,
        { SyncServers(server, server) }, { schema.also { schemaReads++ } }, isOnline = { true },
    )
    val library = Library(session, { serverReads++; rows.two() }, scope, device = notes).also { library -> notes.onSessionEnded = { library.load() } }
    val shown get() = library.state.value as LibraryState.Loaded
    val titles get() = shown.notes.map { it.opened?.text?.title }

    val database: File get() = context.getDatabasePath("notes-${account.userId}.sqlite")
    val keptWords: File get() = File(context.filesDir, "kept-words-${account.userId}")

    /** Runs the main thread until [isDone]. */
    fun until(isDone: () -> Boolean) {
        val end = System.nanoTime() + 20_000_000_000
        while (!isDone()) {
            check(System.nanoTime() < end) { "timed out" }
            shadowOf(Looper.getMainLooper()).idle()
            Thread.sleep(2)
        }
    }

    fun <R> wait(body: suspend () -> R): R {
        val result = scope.async { body() }
        until { result.isCompleted }
        return result.getCompleted()
    }

    fun unlock() {
        wait { session.signInAndUnlock(account) }
        wait { library.load().join() }
    }

    fun unlockAgain() {
        wait { session.unlock(account.passphrase.toCharArray()).join() }
        wait { library.load().join() }
    }

    /** The store as another connection sees it. */
    fun <R> stored(read: (LocalNoteDatabase) -> R): R =
        LocalNoteDatabase.open(context, account.userId, TestAccountSetting(account.userId), SchemaGate()).use(read)
}
