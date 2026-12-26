package com.yidhan.store

import android.content.Context
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.uuid
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.store.stranger
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.sync.BASE
import com.yidhan.store.sync.FakeNoteServer
import com.yidhan.store.sync.FakeTransport
import com.yidhan.store.sync.HERE
import com.yidhan.store.sync.PullResult
import com.yidhan.store.sync.QueueCounts
import com.yidhan.store.sync.SendOutcome
import com.yidhan.store.sync.ServerVersion
import com.yidhan.store.sync.SyncEngine
import com.yidhan.store.sync.SyncPause
import com.yidhan.store.sync.TwoDevices
import com.yidhan.store.sync.drainOf
import com.yidhan.store.sync.markNoteSynced
import com.yidhan.store.sync.queueCounts
import com.yidhan.store.sync.tagCreate
import com.yidhan.store.sync.tagId
import com.yidhan.store.sync.value
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The real driver and files, on the oldest and the newest Android. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 36])
class AndroidDatabaseTest {
    private val context: Context get() = RuntimeEnvironment.getApplication()
    private fun file(user: LowercaseUuid = ownUser): File = context.getDatabasePath(LocalNoteDatabase.fileName(user))

    private fun open(user: LowercaseUuid = ownUser, setting: TestAccountSetting = testAccount) =
        LocalNoteDatabase.open(context, user, setting, SchemaGate())

    private fun saveOne() = open().use { it.apply(fakeWrite("T", "<p>x</p>", isNew = true)) }

    @Test
    fun `an account that may not edit gets no file`() {
        for ((user, setting) in listOf(stranger to testAccount, ownUser to TestAccountSetting(null))) {
            val refusal = assertFailsWith<LocalStoreException> { open(user, setting) }
            assertEquals(LocalStoreException.Reason.EDITING_NOT_ALLOWED, refusal.reason)
            assertFalse(file(user).exists())
        }
    }

    @Test
    fun `a file from a newer build is refused and left alone`() {
        saveOne()
        SQLiteDatabase.openDatabase(file().path, null, SQLiteDatabase.OPEN_READWRITE).use { it.version = 99 }
        val refusal = assertFailsWith<LocalStoreException> { open() }
        assertEquals(LocalStoreException.Reason.NEWER_SCHEMA, refusal.reason)
        SQLiteDatabase.openDatabase(file().path, null, SQLiteDatabase.OPEN_READONLY).use { left ->
            assertEquals(99, left.version)
            assertEquals(1, DatabaseUtils.queryNumEntries(left, "notes"))
            assertEquals(1, DatabaseUtils.queryNumEntries(left, "syncQueue"))
        }
    }

    @Test
    fun `a damaged file is not deleted`() {
        val damaged = ByteArray(8192) { 7 }
        file().parentFile!!.mkdirs()
        file().writeBytes(damaged)
        assertFailsWith<SQLiteException> { open() }
        assertContentEquals(damaged, file().readBytes())
    }

    @Test
    fun `the longest note there can be reads back, alone and in the library`() {
        // Three bytes for each letter, and then a third more.
        val html = "<p>" + "\u0b85".repeat(499_990) + "</p>"
        open().use {
            it.apply(fakeWrite("T", html, isNew = true))
            it.apply(fakeWrite("T", "<p>x</p>", noteTwo, isNew = true))
            assertEquals(html, it.note(noteOne)!!.fields.opened().content)
            assertEquals(setOf(noteOne, noteTwo), it.libraryRows().notes.map { row -> row.id }.toSet())
        }
    }

    @Test
    fun `saves are there after opening again, and each user has a file`() {
        saveOne()
        open(stranger, TestAccountSetting(stranger)).use {
            assertNull(it.note(noteOne))
            assertEquals(0, it.queueEntries().size)
        }
        assertNotEquals(file(), file(stranger))
        open().use {
            it.apply(fakeWrite("T", "<p>xy</p>"))
            assertEquals("<p>xy</p>", it.note(noteOne)!!.fields.opened().content)
            assertEquals(listOf(QueueOperation.CREATE, QueueOperation.UPDATE), it.queueEntries().map { entry -> entry.operation })
        }
    }

    /** The queries of the changes and the sends, through Android's own SQLite calls. */
    @Test
    fun `changes are stored, sent and settled`() = open().use { store ->
        val server = FakeNoteServer()
        fun sync() = runBlocking {
            SyncEngine(store, server, server, CoroutineScope(Dispatchers.IO), SyncPause(), isOnline = { true }).fullSync().push!!
        }
        store.apply(fakeWrite("T", "<p>1</p>", isNew = true))
        val tag = store.createTag("Work", 1)
        assertTrue(store.addTag(tag, noteOne, 1))
        assertFalse(store.addTag(tag, noteOne, 2))
        assertTrue(store.setPinned(noteOne, true, 3))
        assertEquals(4, sync().processed)
        assertEquals(SyncStatus.SYNCED, store.note(noteOne)!!.syncStatus)
        assertTrue(store.renameTag(tag, "Job", 4))
        server.remove(noteOne)
        assertTrue(store.moveToTrash(noteOne, 5))
        assertEquals(2, sync().processed)
        assertEquals(1, sync().processed)
        assertEquals(setOf("$noteOne:$tag"), server.links)
        assertTrue(store.restoreFromTrash(noteOne, 6))
        store.apply(fakeWrite("T", "<p>2</p>"))
        server.update(noteOne, JsonObject(mapOf("content_hash" to JsonPrimitive("other words"))))
        assertEquals(1, sync().conflicts)
        assertEquals("other words", store.conflict(noteOne)!!.serverContentHash)
        assertFalse(store.addStarterNotes(emptyList()))
        store.moveToTrash(noteOne, 7)
        assertEquals(listOf(noteOne), store.deletePermanently(listOf(noteOne), 8))
        store.markNoteSynced(noteOne, ServerVersion(ServerNoteRow.read(server.notes.getValue(noteOne.value))))
        assertTrue(store.deletePermanently(noteOne, 8))
        assertTrue(store.deleteTag(tag, 9))
        assertFalse(store.deleteTag(tag, 10))
        assertEquals(2, sync().processed)
        assertEquals(emptyMap(), server.notes + server.tags)
        assertTrue(store.addStarterNotes(emptyList()))
    }

    /** On Android's own connections: a pull, a restore and a long read must not hold up what the main thread reads. */
    @Test
    fun `a read does not wait for a transaction on another thread`() = open().use { store ->
        store.apply(fakeWrite("T", "<p>1</p>", isNew = true))
        val (inside, read) = CountDownLatch(1) to CountDownLatch(1)
        val writer = thread {
            store.tables.transaction {
                store.tables.notesQueries.setPinned(true, 5, noteOne.value)
                inside.countDown()
                check(read.await(20, TimeUnit.SECONDS)) { "the read waited for the transaction" }
            }
        }
        inside.await()
        assertEquals(false, store.libraryRows().notes.single().pinned)
        assertEquals(1, store.queueCounts().pending)
        assertEquals(1, store.libraryRows(noteOne).notes.size)
        store.tagRows()
        assertEquals(1L, read.count.also { read.countDown() })
        writer.join()
        assertEquals(true, store.libraryRows().notes.single().pinned)
    }

    /** The queries of a pull, the same way. */
    @Test
    fun `a pull stores, removes and leaves alone`() = open().use { store ->
        val devices = TwoDevices(store)
        for (note in listOf(noteOne, noteTwo)) devices.otherDeviceMakes(id = note)
        devices.otherDeviceSetsTag(tagId(1), "Work")
        for (note in listOf(noteOne, noteTwo)) devices.otherDeviceLinks(note, tagId(1))
        runBlocking {
            assertEquals(PullResult(pulledNotes = 2, pulledTags = 1, addedLinks = 2), devices.pull())
            assertEquals(PullResult(), devices.pull())
            devices.edit()
            devices.otherDeviceWrites("<p>2</p>")
            devices.server.remove(noteTwo)
            assertEquals(PullResult(deletedNotes = 1), devices.pull())
            assertEquals(HERE, devices.localText)
            assertEquals(1, devices.fullSync().push?.conflicts)
            devices.otherDeviceWrites(BASE)
            devices.pull()
            assertEquals(devices.row.value("content_hash"), store.conflict(noteOne)!!.serverContentHash)
            devices.server.tags.clear()
            assertEquals(PullResult(deletedTags = 1), devices.pull())
            assertEquals(emptyList(), store.tagLinks(noteOne))
        }
    }

    /** The editor saves on one thread while a run sends on others. The tables are one file. */
    @Test
    fun `saves during a run lose nothing, and nothing goes twice`() = open().use { store ->
        store.apply(fakeWrite("T", "<p>0</p>", isNew = true))
        repeat(40) { store.tagCreate(uuid("f0e1d2c3-bbbb-4bbb-8ccc-%012d".format(it))) }
        val transport = FakeTransport { _, _ -> delay(1).let { SendOutcome.Processed } }
        runBlocking {
            val drain = CoroutineScope(Dispatchers.IO).drainOf(store, transport)
            val run = async(Dispatchers.IO) { drain.drain() }
            for (words in 1..40) {
                store.apply(fakeWrite("T", "<p>$words</p>"))
                delay(1)
            }
            assertEquals(41, run.await().processed)
            assertEquals(QueueCounts(pending = 1, blocked = 0), store.queueCounts())
            assertEquals(1, drain.drain().processed)
        }
        assertEquals(emptyList(), store.queueEntries())
        assertEquals(transport.sentIds.distinct(), transport.sentIds)
        assertEquals("<p>40</p>", store.note(noteOne)!!.fields.opened().content)
    }
}
