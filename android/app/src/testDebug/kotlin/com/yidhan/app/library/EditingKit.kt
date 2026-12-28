package com.yidhan.app.library

import android.content.Context
import android.os.Looper
import android.view.inputmethod.InputMethodManager
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.session.AccountGateway
import com.yidhan.app.session.signInAndUnlock
import com.yidhan.app.session.testSession
import com.yidhan.core.crypto.EncryptedNote
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.letters.FakeLetterServer
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.PulledRows
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.ServerNoteTagRow
import com.yidhan.core.library.ServerTagRow
import com.yidhan.core.library.noteId
import com.yidhan.core.library.toJson
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.writeOf
import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.LiveServer
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaGate
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.SchemaGuard
import com.yidhan.core.sync.SchemaVersionRead
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailure
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.KeyRecordStorage
import com.yidhan.core.vault.webAccount
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.sync.queueCounts
import java.io.File
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.CoroutineContext
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.toJavaDuration
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.channels.SendChannel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.channelFlow
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive
import org.robolectric.Shadows.shadowOf

/** Whether the line over [open] says so. */
internal fun SyncedNotes.isSynced(open: OpenNote) = status(open) == NoteSaveCopy.SYNCED

/** One user's notes and tags on a server in memory. */
class MemoryServer(override val userId: LowercaseUuid) : PullServer, NoteWriteServer, LiveServer {
    val notes = ConcurrentHashMap<LowercaseUuid, ServerNoteRow>()
    val tags = ConcurrentHashMap<LowercaseUuid, ServerTagRow>()
    val links: MutableSet<ServerNoteTagRow> = ConcurrentHashMap.newKeySet()

    /** Puts a tag there as another device would, on these [notes]. */
    fun putTag(id: LowercaseUuid, name: String, vararg notes: LowercaseUuid) {
        tags[id] = ServerTagRow(id.value, name, "stone", createdAt = now(), updatedAt = now())
        links += notes.map { ServerNoteTagRow(it.value, id.value) }
    }

    /** Deletes it as another device would. */
    fun dropTag(id: LowercaseUuid) {
        tags.remove(id)
        links.removeIf { it.tagId == id.value }
    }

    /** Every write, as `insert` or `update` and the note's id. */
    val writes = mutableListOf<String>()

    @Volatile
    var isDown = false

    /** Every request is answered with this error. */
    @Volatile
    var fails: Int? = null

    /** The server has ended the session. */
    @Volatile
    var hasEnded = false

    /** Every request waits for it. */
    @Volatile
    var holding: CompletableDeferred<Unit>? = null

    /** The open live streams, and how many were ever opened. */
    private val streams = CopyOnWriteArrayList<SendChannel<LiveEvent>>()
    val open get() = streams.size

    @Volatile
    var opened = 0
        private set

    /** What the session has every request wait for (`AuthGateway.beforeRequests`). */
    @Volatile
    var beforeRequests: suspend () -> Unit = {}

    /** As the real client says it to sync (`SyncRequests`). */
    private suspend fun askFirst() = try {
        beforeRequests()
    } catch (error: AuthGatewayException) {
        throw if (error.reason == AuthGatewayException.Reason.SESSION_REJECTED) SessionEndedException() else SyncFailureException(SyncFailure.noAnswer())
    }

    override fun events(): Flow<LiveEvent> = channelFlow {
        askFirst()
        if (hasEnded) throw SessionEndedException()
        if (isDown) throw SyncFailureException(SyncFailure.noAnswer())
        opened++
        streams += channel
        try {
            send(LiveEvent.Opened)
            awaitCancellation()
        } finally {
            streams -= channel
        }
    }

    /** As [put], and every open stream hears of it. */
    fun putLive(row: ServerNoteRow) {
        put(row)
        streams.forEach { it.trySend(LiveEvent.NoteChanged(notes.getValue(row.id))) }
    }

    /** Every request that reads or writes. */
    val requests = AtomicInteger()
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

    /** The next write is done, and its answer lost: the app was ended before it came. */
    @Volatile
    var losesAnswer = false

    /** The next writes wait for it, and nothing can call them back. */
    @Volatile
    var writing: CompletableDeferred<Unit>? = null

    private suspend fun <R> write(body: () -> R): R {
        withContext(NonCancellable) { writing?.await() }
        val done = answer(body)
        if (losesAnswer) throw SyncFailureException(SyncFailure.noAnswer())
        return done
    }

    private suspend fun <R> answer(body: () -> R): R {
        askFirst()
        requests.incrementAndGet()
        holding?.await()
        if (hasEnded) throw SessionEndedException()
        fails?.let { throw SyncFailureException(SyncFailure("fake failure", it)) }
        if (isDown) throw SyncFailureException(SyncFailure.noAnswer())
        return synchronized(this, body)
    }

    override suspend fun notes(changedAfter: Instant?) = answer {
        notes.values.filter { changedAfter == null || Instant.parse(it.updatedAt) > changedAfter }.sortedBy { it.updatedAt }
    }

    override suspend fun noteIds() = answer { notes.keys.toSet() }
    override suspend fun tags(changedAfter: Instant?) = answer { tags.values.toList() }
    override suspend fun tagIds() = answer { tags.keys.toSet() }
    override suspend fun tagLinks() = answer { links.toList() }
    override suspend fun tagLinks(noteId: LowercaseUuid) = answer { links.filter { it.noteId == noteId.value } }
    override suspend fun note(id: LowercaseUuid) = answer { notes[id] }

    override suspend fun insertNote(row: JsonObject) = write {
        val made = ServerNoteRow.read(JsonObject(mapOf("user_id" to JsonPrimitive(userId.value), "updated_at" to JsonPrimitive(now())) + row))
        writes += "insert ${made.id}"
        made.also { notes[it.id] = it }
    }

    override suspend fun updateNote(id: LowercaseUuid, changes: JsonObject, ifUpdatedAt: String?) = write {
        val old = notes[id]?.takeIf { ifUpdatedAt == null || it.updatedAt == ifUpdatedAt } ?: return@write null
        writes += "update $id"
        ServerNoteRow.read(JsonObject(old.toJson() + changes + ("updated_at" to JsonPrimitive(now())))).also { notes[id] = it }
    }

    override suspend fun deleteNote(id: LowercaseUuid) = answer { notes.remove(id); Unit }
    override suspend fun tag(id: LowercaseUuid) = answer { tags[id] }
    override suspend fun tagNamed(name: String) = answer { tags.values.find { it.name == name } }
    override suspend fun insertTag(row: JsonObject) = write {
        ServerTagRow.read(JsonObject(mapOf("created_at" to JsonPrimitive(now()), "updated_at" to JsonPrimitive(now())) + row)).also { tags[LowercaseUuid.parse(it.id)!!] = it }
    }

    override suspend fun updateTag(id: LowercaseUuid, changes: JsonObject) = write {
        tags.computeIfPresent(id) { _, old -> old.copy(name = changes["name"]?.jsonPrimitive?.content ?: old.name, updatedAt = now()) }
    }

    override suspend fun deleteTag(id: LowercaseUuid) = answer { dropTag(id) }
    override suspend fun addTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) = answer { links += ServerNoteTagRow(noteId.value, tagId.value) }
    override suspend fun removeTagLink(noteId: LowercaseUuid, tagId: LowercaseUuid) = answer { links -= ServerNoteTagRow(noteId.value, tagId.value) }
}

/** What was asked of Android. */
class FakeSends : BackgroundSends {
    /** One waits. */
    var isScheduled = false

    override fun schedule() {
        isScheduled = true
    }

    override fun cancel() {
        isScheduled = false
    }
}

/**
 * The app's session, library and store over a [MemoryServer], for one account in memory. Another one
 * with the same [server] is the app started again on the same phone.
 */
class EditingApp(
    mayEdit: Boolean = true,
    val account: AccountVector = webAccount("migrated"),
    val server: MemoryServer = MemoryServer(account.userId),
    /** Signed in from before. */
    isRemembered: Boolean = false,
    gateway: AuthGateway = AccountGateway(account, isRemembered),
    /** The copy of the key records on this phone. */
    keyRecords: KeyRecordStorage? = null,
    /** Where the disk is read, and sync runs. On the main thread nothing is left to chance. */
    work: CoroutineContext = Dispatchers.IO,
) {
    val rows by lazy { LibraryRows(account) }
    val letters = FakeLetterServer()
    val sends = FakeSends()

    @Volatile
    var isOnline = true
    val context: Context = ApplicationProvider.getApplicationContext()
    val scope = CoroutineScope(Dispatchers.Main.immediate)
    var schema: SchemaVersionRead = SchemaVersionRead.Version(SchemaGuard.REQUIRED_VERSION)
    var schemaReads = 0
    var clientVersion: ClientVersionRead = ClientVersionRead.MinVersion(1)
    var clientVersionReads = 0
    val clientVersionGate = ClientVersionGate(clientVersion = 1)

    /** Reads of the server's notes the old way, for an account that may not edit. */
    var serverReads = 0

    /** What that way reads. */
    var readOnly: () -> PulledRows = { rows.two() }
    val session: AppSession = testSession(account, scope, gateway, accountData = { notes }, keyRecords = keyRecords) { 5.seconds }

    init {
        server.beforeRequests = { gateway.beforeRequests() }
    }

    val notes: SyncedNotes = SyncedNotes(
        context, session.keyHolder, TestAccountSetting(account.userId.takeIf { mayEdit }), scope,
        { SyncServers(server, server, server, letters) }, { schema.also { schemaReads++ } }, ::isOnline,
        isSignedIn = { session.state.value.user?.id == it }, sends, work,
        // Robolectric opens a keyboard without telling the window how much room it takes.
        isKeyboardOpen = { shadowOf(context.getSystemService(InputMethodManager::class.java)).isSoftInputVisible },
        clientVersion = { clientVersion.also { clientVersionReads++ } },
        clientVersionGate = clientVersionGate,
    )
    val library = Library(session, { serverReads++; readOnly() }, scope, device = notes).also { notes.library = it }
    val shown get() = library.state.value as LibraryState.Loaded
    val titles get() = shown.notes.map { it.opened?.text?.title }

    val database: File get() = context.getDatabasePath("notes-${account.userId}.sqlite")
    val keptWords: File get() = File(context.filesDir, "kept-words-${account.userId}")

    /** Saves note [number], as its screen would. Nothing is asked to send it, and no key is needed. */
    fun save(number: Int, title: String) = stored { store ->
        val words = rows.note(number, title).fields
        val note = EncryptedNote(words.encryptedPayload!!, words.encryptionIv!!, words.contentHash!!, words.encryptionVersion!!)
        store.apply(writeOf(note, noteId(number), account.userId, isNew = store.note(noteId(number)) == null, System.currentTimeMillis()))
    }

    val waiting: Long get() = stored { it.queueCounts().pending }

    /** Every file that names the account. */
    val files: List<String> get() = listOf(database.parentFile!!, context.filesDir).flatMap { it.list().orEmpty().toList() }.filter { account.userId.value in it }

    fun goOnline(isOnline: Boolean) {
        this.isOnline = isOnline
        if (isOnline) session.connectionReturned()
        notes.connectionChanged(isOnline)
    }

    /** Lets everything run that is due, and [time] pass. */
    fun pass(time: Duration = 0.seconds) = repeat(20) {
        shadowOf(Looper.getMainLooper()).idleFor(time.toJavaDuration().dividedBy(20))
        Thread.sleep(5)
    }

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
