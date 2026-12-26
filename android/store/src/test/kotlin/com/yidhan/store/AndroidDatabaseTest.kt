package com.yidhan.store

import android.content.Context
import android.database.DatabaseUtils
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.store.stranger
import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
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

    private fun saveOne() = LocalNoteDatabase.open(context, ownUser, testAccount).use { it.apply(fakeWrite("T", "<p>x</p>", isNew = true)) }

    @Test
    fun `an account that may not edit gets no file`() {
        for ((user, setting) in listOf(stranger to testAccount, ownUser to TestAccountSetting(null))) {
            val refusal = assertFailsWith<LocalStoreException> { LocalNoteDatabase.open(context, user, setting) }
            assertEquals(LocalStoreException.Reason.EDITING_NOT_ALLOWED, refusal.reason)
            assertFalse(file(user).exists())
        }
    }

    @Test
    fun `a file from a newer build is refused and left alone`() {
        saveOne()
        SQLiteDatabase.openDatabase(file().path, null, SQLiteDatabase.OPEN_READWRITE).use { it.version = 99 }
        val refusal = assertFailsWith<LocalStoreException> { LocalNoteDatabase.open(context, ownUser, testAccount) }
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
        assertFailsWith<SQLiteException> { LocalNoteDatabase.open(context, ownUser, testAccount) }
        assertContentEquals(damaged, file().readBytes())
    }

    @Test
    fun `saves are there after opening again, and each user has a file`() {
        saveOne()
        LocalNoteDatabase.open(context, stranger, TestAccountSetting(stranger)).use {
            assertNull(it.note(noteOne))
            assertEquals(0, it.queueEntries().size)
        }
        assertNotEquals(file(), file(stranger))
        LocalNoteDatabase.open(context, ownUser, testAccount).use {
            it.apply(fakeWrite("T", "<p>xy</p>"))
            assertEquals("<p>xy</p>", it.note(noteOne)!!.fields.opened().content)
            assertEquals(listOf(QueueOperation.CREATE, QueueOperation.UPDATE), it.queueEntries().map { entry -> entry.operation })
        }
    }
}
