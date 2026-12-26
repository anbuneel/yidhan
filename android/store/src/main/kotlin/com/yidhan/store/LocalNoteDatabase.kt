package com.yidhan.store

import android.content.Context
import androidx.sqlite.db.SupportSQLiteDatabase
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.android.AndroidSqliteDriver
import com.yidhan.core.crypto.EncryptedNote
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.store.EditingPermission
import com.yidhan.core.store.NoteWrite
import com.yidhan.core.store.NoteWriteStore
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.db.NoteTables
import com.yidhan.store.db.NoteTags
import com.yidhan.store.db.Notes
import com.yidhan.store.db.SyncQueue
import com.yidhan.store.db.Tags
import com.yidhan.store.sync.PULL_STEP_NANOS
import com.yidhan.store.sync.QueuedEntity
import com.yidhan.store.sync.enqueue
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Why the local store refused. Nothing was written. */
class LocalStoreException(val reason: Reason) : Exception(reason.name) {
    enum class Reason {
        /** `EditingPermission` does not allow this user to edit. */
        EDITING_NOT_ALLOWED,

        /** The write is for another user. */
        WRONG_USER,

        /** An update to a note that has no row here. The web refuses it too. */
        NOTE_MISSING,

        /** The server's database is known to lack a migration this build needs (`SchemaGuard`). */
        DATABASE_BEHIND,

        /** A newer build wrote the file. It is left as it is. */
        NEWER_SCHEMA,
    }
}

/**
 * One user's notes and sync queue on this device (`LocalNoteDatabase.swift`; the Dexie database
 * in `src/lib/offlineDb.ts`). Ciphertext only: nothing decrypted is handed to SQLite, so its
 * journal cannot hold any either.
 *
 * Each user has their own file. A second user on the phone sees none of the first one's rows. A
 * sign-out deletes the file. When a session ended by itself, the queued changes are there when that
 * user comes back.
 */
class LocalNoteDatabase internal constructor(
    override val userId: LowercaseUuid,
    private val driver: SqlDriver,
    private val testAccount: TestAccountSetting,
    private val schemaGate: SchemaGate,
) : NoteWriteStore, AutoCloseable {
    internal val tables = NoteTables(
        driver,
        notesAdapter = Notes.Adapter(stored<SyncStatus>()),
        noteTagsAdapter = NoteTags.Adapter(stored<SyncStatus>()),
        tagsAdapter = Tags.Adapter(stored<SyncStatus>()),
        syncQueueAdapter = SyncQueue.Adapter(stored<QueueOperation>(), stored<QueueEntityType>(), stored<QueueStatus>()),
    )

    /** Tests fail a write here, between the row and its queue entry. */
    internal var betweenRowAndQueue: () -> Unit = {}

    /** Tests make the steps of a pull shorter or longer, and change something between two of them. */
    internal var pullStepNanos = PULL_STEP_NANOS
    internal var betweenSteps: () -> Unit = {}

    /**
     * The row and its queue entry, in one transaction.
     *
     * - A row that is here gets the new ciphertext, and its earlier queued `update` entries make
     *   way for one new one, blocked ones too (`updateEncryptedNote`). A queued `create` stays.
     * - A new note gets a row and a `create`.
     */
    override fun apply(write: NoteWrite) = put(write, mayInsert = write.isNew)

    internal fun put(write: NoteWrite, mayInsert: Boolean) {
        checkWritable(write.userId)
        val id = write.noteId.value
        val note = write.encrypted
        tables.transaction {
            val updated = tables.notesQueries.updateText(
                now = write.savedAt,
                encryptedPayload = note.ciphertext,
                encryptionIv = note.iv,
                encryptionVersion = note.version.toLong(),
                contentHash = note.contentHash,
                id = id,
            ).value > 0
            if (!updated) {
                if (!mayInsert) throw LocalStoreException(LocalStoreException.Reason.NOTE_MISSING)
                tables.notesQueries.insertNew(
                    id = id,
                    userId = userId.value,
                    now = write.savedAt,
                    encryptedPayload = note.ciphertext,
                    encryptionIv = note.iv,
                    encryptionVersion = note.version.toLong(),
                    contentHash = note.contentHash,
                )
            }
            betweenRowAndQueue()
            enqueue(
                if (updated) QueueOperation.UPDATE else QueueOperation.CREATE,
                QueuedEntity.Note(write.noteId),
                payload(note, pinned = if (updated) null else false),
                now = write.savedAt,
            )
        }
    }

    /** Every write to this database starts here. */
    internal fun checkWritable(writer: LowercaseUuid) {
        requireEditing(userId, testAccount)
        if (writer != userId) throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
        if (schemaGate.blocksWrites) throw LocalStoreException(LocalStoreException.Reason.DATABASE_BEHIND)
    }

    fun note(id: LowercaseUuid): StoredNoteRow? = tables.notesQueries.byId(id.value).executeAsOneOrNull()

    /** The server's version of a note in conflict, or null when none is kept. */
    fun conflict(noteId: LowercaseUuid): StoredConflict? = tables.syncQueries.conflict(noteId.value).executeAsOneOrNull()

    fun tag(id: LowercaseUuid): StoredTag? = tables.tagsQueries.tagById(id.value).executeAsOneOrNull()

    fun tags(): List<StoredTag> = tables.tagsQueries.allTags().executeAsList()

    fun tagLinks(noteId: LowercaseUuid): List<StoredTagLink> = tables.tagsQueries.linksOfNote(noteId.value).executeAsList()

    /** Every entry, in the order they were queued. */
    fun queueEntries(): List<QueueEntry> = tables.syncQueueQueries.all().executeAsList()

    override fun close() = driver.close()

    companion object {
        /**
         * Opens the file for [userId], making it the first time. Refused before anything touches
         * the disk when this user may not edit. Reads the disk: call it off the main thread.
         *
         * [schemaGate] is the app's one gate. While it says the server's database is behind, the
         * file still opens and reads, and every write is refused.
         */
        fun open(context: Context, userId: LowercaseUuid, testAccount: TestAccountSetting, schemaGate: SchemaGate): LocalNoteDatabase {
            requireEditing(userId, testAccount)
            val driver = AndroidSqliteDriver(NoteTables.Schema, context, fileName(userId), callback = Callback, windowSizeBytes = LONGEST_ROW_BYTES)
            try {
                val database = LocalNoteDatabase(userId, driver, testAccount, schemaGate)
                // The driver opens the file on first use. A file this build cannot use must fail here.
                database.note(userId)
                return database
            } catch (error: Exception) {
                driver.close()
                throw error
            }
        }

        /** Android reads rows through a window of 2 MB, and throws at a longer one. A note at the web's limits takes up to about 4 MB. */
        private const val LONGEST_ROW_BYTES = 8L * 1024 * 1024

        /** Whether [userId] has a file here. Reads nothing in it. */
        fun exists(context: Context, userId: LowercaseUuid): Boolean = context.getDatabasePath(fileName(userId)).exists()

        /** Deletes [userId]'s file and its journal, for a user who may not edit any more too. Close it first. */
        fun delete(context: Context, userId: LowercaseUuid) {
            context.deleteDatabase(fileName(userId))
        }

        internal fun fileName(userId: LowercaseUuid) = "notes-$userId.sqlite"

        private fun requireEditing(userId: LowercaseUuid, testAccount: TestAccountSetting) {
            if (!EditingPermission.allowsEditing(userId, testAccount)) {
                throw LocalStoreException(LocalStoreException.Reason.EDITING_NOT_ALLOWED)
            }
        }

        /** What `createEncryptedNote` and `updateEncryptedNote` queue, in the server's column names. Only a create has [pinned]. */
        internal fun payload(note: EncryptedNote, pinned: Boolean?) = buildJsonObject {
            put("title", "")
            put("content", "")
            put("encrypted_payload", note.ciphertext)
            put("encryption_iv", note.iv)
            put("encryption_version", note.version)
            put("content_hash", note.contentHash)
            if (pinned != null) put("pinned", pinned)
        }
    }

    private object Callback : AndroidSqliteDriver.Callback(NoteTables.Schema) {
        /** So that a read has a connection of its own, and does not wait for a transaction. */
        override fun onConfigure(db: SupportSQLiteDatabase) {
            super.onConfigure(db)
            db.enableWriteAheadLogging()
        }

        override fun onDowngrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) =
            throw LocalStoreException(LocalStoreException.Reason.NEWER_SCHEMA)

        /**
         * Android would delete the file, and the unsent changes in it. Keep it: opening then
         * throws, and nothing is lost that could still be read.
         */
        override fun onCorruption(db: SupportSQLiteDatabase) = Unit
    }
}
