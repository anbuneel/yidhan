package com.yidhan.app.library

import android.content.Context
import com.yidhan.app.conflict.NoteConflicts
import com.yidhan.app.conflict.StoredConflicts
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.letters.LetterServer
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.session.UnsentWork
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.LiveServer
import com.yidhan.core.sync.NoteWriteServer
import com.yidhan.core.sync.PullServer
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.LocalStoreException
import com.yidhan.store.sync.LiveUpdates
import com.yidhan.store.sync.SyncEngine
import com.yidhan.store.sync.SyncPause
import com.yidhan.store.sync.unsent
import java.io.File
import java.io.IOException
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** What sync and sharing need of the server, for one user. */
class SyncServers(val pull: PullServer, val write: NoteWriteServer, val live: LiveServer, val letters: LetterServer)

/** All that this phone keeps of one user's notes: the database and the words no save could store. */
internal class AccountFiles(private val context: Context, private val userId: LowercaseUuid) {
    val keptWords = KeptWordsFile(context, userId)

    /** An empty file, here from the reader's sign-out until the other two are gone. */
    private val leaving = File(context.filesDir, LEAVING + userId)

    val hasDatabase get() = LocalNoteDatabase.exists(context, userId)
    val isLeaving get() = leaving.exists()

    /** From here on the files go, also when the app is ended first. */
    fun leave() {
        try {
            leaving.createNewFile()
        } catch (_: IOException) {
            // A full disk. They are deleted all the same, only not after the end of the process.
        }
    }

    /** Close the database first. */
    fun delete() {
        leave()
        LocalNoteDatabase.delete(context, userId)
        keptWords.delete()
        if (!hasDatabase && !keptWords.exists) leaving.delete()
    }

    companion object {
        private const val LEAVING = "signed-out-"

        /** The users whose files are still to go. */
        fun leaving(context: Context): List<LowercaseUuid> =
            context.filesDir.list().orEmpty().filter { it.startsWith(LEAVING) }.mapNotNull { LowercaseUuid.parse(it.removePrefix(LEAVING)) }
    }
}

/**
 * The one open store with its one [SyncEngine], and the files behind it.
 *
 * The store stays open when the vault locks: it holds ciphertext only. It closes when its user signs
 * out or another one opens theirs. One thing happens to a store at a time, so nothing opens one that
 * is being deleted.
 */
internal class NoteStores(
    private val context: Context,
    private val testAccount: TestAccountSetting,
    /** Null when the build has no Supabase project, or does not let this user edit. */
    private val servers: (LowercaseUuid) -> SyncServers?,
    /** From any thread. No store opens for anyone else: work that began before a sign-out can end after it. */
    private val isSignedIn: (LowercaseUuid) -> Boolean,
    private val isOnline: () -> Boolean,
    private val held: () -> HeldKeys?,
    private val work: CoroutineContext,
    val clientVersionGate: ClientVersionGate = ClientVersionGate(),
) {
    class Opened(
        val store: LocalNoteDatabase,
        val engine: SyncEngine,
        val live: LiveUpdates,
        private val runs: Job,
        val conflicts: NoteConflicts,
        val letters: LetterServer,
    ) {
        suspend fun endRuns() {
            engine.stop()
            // A stopped run may still write down an answer.
            runs.children.toList().joinAll()
        }
    }

    /** The app's one answer to whether the database has the migrations this build needs. */
    val gate = SchemaGate()
    private val pause = SyncPause()
    private val oneAtATime = Mutex()

    @Volatile
    var current: Opened? = null
        private set

    private suspend fun <R> alone(body: suspend () -> R): R = withContext(work) { oneAtATime.withLock { body() } }

    private fun files(userId: LowercaseUuid) = AccountFiles(context, userId)

    /**
     * Throws [LocalStoreException] for a user who may not edit, or is not signed in, and an
     * [IOException] when files that a sign-out left do not go.
     */
    suspend fun open(userId: LowercaseUuid): Opened = alone { opened(userId) }

    /** As [open], but makes no file: null when there is none. */
    suspend fun openExisting(userId: LowercaseUuid): Opened? = alone { if (files(userId).hasDatabase) opened(userId) else null }

    private suspend fun opened(userId: LowercaseUuid): Opened {
        if (!isSignedIn(userId)) throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
        current?.let {
            if (it.store.userId == userId) return it
            current = null
            it.endRuns()
            it.store.close()
        }
        val files = files(userId)
        if (files.isLeaving) {
            files.delete()
            // The next launch would delete what is written from now on.
            if (files.isLeaving) throw IOException("The files of an earlier sign-out are still here")
        }
        val servers = servers(userId) ?: throw LocalStoreException(LocalStoreException.Reason.EDITING_NOT_ALLOWED)
        val store = LocalNoteDatabase.open(context, userId, testAccount, gate)
        val runs = SupervisorJob()
        val engine = SyncEngine(store, servers.pull, servers.write, CoroutineScope(work + runs), pause, isOnline, clientVersionGate)
        return Opened(store, engine, LiveUpdates(engine, servers.live), runs, StoredConflicts(store, engine, held), servers.letters).also { current = it }
    }

    /** Runs [body] on [store], which nothing closes or deletes meanwhile. Throws when that has happened already. */
    suspend fun <R> use(store: LocalNoteDatabase, body: (LocalNoteDatabase) -> R): R = alone {
        if (current?.store !== store) throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
        body(store)
    }

    /** What [userId]'s files hold that the server does not. [kept] is a note whose words no save could store, when that is known. */
    suspend fun unsent(userId: LowercaseUuid, kept: LowercaseUuid?): UnsentWork = alone { unsentNow(userId, kept) }

    private fun unsentNow(userId: LowercaseUuid, kept: LowercaseUuid?): UnsentWork {
        val files = files(userId)
        val stored = try {
            when {
                !files.hasDatabase -> null
                current?.store?.userId == userId -> current?.store?.unsent()
                else -> LocalNoteDatabase.open(context, userId, testAccount, gate).use { it.unsent() }
            }
        } catch (_: Exception) {
            return UnsentWork.Unknown
        }
        val notes = stored?.notes.orEmpty() + setOfNotNull(kept)
        return when {
            // The file does not say which note its words are of, and it may be one of these.
            kept == null && files.keptWords.exists -> if (notes.isEmpty()) UnsentWork.Notes(1) else UnsentWork.Unknown
            notes.isNotEmpty() -> UnsentWork.Notes(notes.size, stored?.hasBlocked == true)
            stored?.hasTagChanges == true -> UnsentWork.OtherChanges(stored.hasBlocked)
            else -> UnsentWork.Nothing
        }
    }

    /** `AccountData.delete`. False when the files stay, because of what is unsent. */
    suspend fun delete(userId: LowercaseUuid, evenUnsent: Boolean): Boolean = withContext(NonCancellable) {
        alone {
            val files = files(userId)
            // Before the wait for the runs, which the app may not live to the end of.
            if (evenUnsent) files.leave()
            val open = current?.takeIf { it.store.userId == userId }
            open?.endRuns()
            if (!evenUnsent && unsentNow(userId, kept = null) != UnsentWork.Nothing) return@alone false
            files.leave()
            if (open != null) {
                current = null
                open.store.close()
            }
            files.delete()
            true
        }
    }

    /** Finishes the deletions that the end of the process cut short. */
    suspend fun finishDeletions() = alone {
        for (userId in AccountFiles.leaving(context)) if (current?.store?.userId != userId) files(userId).delete()
    }
}
