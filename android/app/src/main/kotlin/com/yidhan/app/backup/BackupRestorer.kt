package com.yidhan.app.backup

import android.content.ContentResolver
import android.net.Uri
import android.provider.OpenableColumns
import com.yidhan.app.library.SyncedNotes
import com.yidhan.core.backup.BackupCopy
import com.yidhan.core.backup.BackupException
import com.yidhan.core.backup.BackupRefusedException
import com.yidhan.core.backup.BackupRestorePlan
import com.yidhan.core.backup.EncryptedBackup
import com.yidhan.core.backup.PreparedRestore
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryState
import com.yidhan.store.LocalStoreException
import com.yidhan.store.RestoreResult
import com.yidhan.store.restoreBackup
import com.yidhan.store.sameNotes
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.time.Instant
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What a backup holds, shown before anything is written. */
data class BackupSummary(
    val fileName: String,
    val notes: Int,
    val tags: Int,
    val newTags: Int,
    /** When the file says it was made. */
    val createdAt: Instant?,
)

sealed interface RestoreState {
    data object Idle : RestoreState

    /** The file the reader picked is read into memory. */
    data object Reading : RestoreState

    /** It is a backup. [error] says why the last passphrase did not open it. */
    data class NeedsPassphrase(val fileName: String, val error: String? = null) : RestoreState
    data class Opening(val fileName: String) : RestoreState

    /** Nothing is written until the reader says so. */
    data class Review(val summary: BackupSummary) : RestoreState
    data class Restoring(val summary: BackupSummary) : RestoreState
    data class Done(val result: RestoreResult) : RestoreState

    /** The restore has ended, and nothing was written. */
    data class Failed(val reason: String) : RestoreState
}

/**
 * Restores one `.yidhan` backup into the open account (`BackupRestorer.swift`): a file, its own
 * passphrase, a look at what is in it, then the write.
 *
 * - Only for the account that may edit, as every control that writes. The store asks again.
 * - A file that is too large, no backup or damaged is refused before a passphrase is asked for. A
 *   wrong passphrase asks again. Any other failure ends the restore with its reason.
 * - The write is one transaction, off this thread: it is there whole or not at all. A lock while it
 *   runs takes all of it back.
 * - A lock or a sign-out at any step ends the restore, and the file and its notes leave memory. The
 *   reader is told after the next unlock.
 * - Nothing is copied to a file, and the passphrase is not kept.
 *
 * On the session's thread, like [SyncedNotes]. It lives as long as the app, so turning the phone
 * while the file screen is open loses nothing.
 */
class BackupRestorer(
    private val resolver: ContentResolver,
    private val library: Library,
    private val notes: SyncedNotes?,
    private val scope: CoroutineScope,
    /** Made off this thread at its first use. */
    private val backup: suspend () -> EncryptedBackup,
    private val work: CoroutineContext = Dispatchers.Default,
    private val now: () -> Instant = Instant::now,
) {
    private val mutableState = MutableStateFlow<RestoreState>(RestoreState.Idle)
    val state: StateFlow<RestoreState> = mutableState.asStateFlow()

    private class Chosen(val name: String, val bytes: ByteArray, val createdAt: Instant?)

    private var chosen: Chosen? = null
    private var plan: BackupRestorePlan? = null
    private var job: Job? = null

    /** Taken once: by the write as it ends, or by whatever ends the restore first. */
    private var writeEnd: AtomicBoolean? = null

    /** Whose restore this is, from the tap on "Restore a backup". Null after the app was started again since. */
    private var owner: LowercaseUuid? = null

    init {
        library.onCleared {
            when (state.value) {
                RestoreState.Idle, is RestoreState.Done, is RestoreState.Failed -> Unit
                // A sync that found an unsafe row takes the notes away with no lock.
                else -> end(RestoreState.Failed(if (library.userId == null) BackupCopy.LOCKED else BackupCopy.NOT_LOADED))
            }
        }
    }

    /** Whether [user] may restore at all. */
    fun isFor(user: LowercaseUuid) = notes?.holds(user) == true

    /** The file screen opens. */
    fun asking() {
        cancel()
        owner = library.userId
    }

    /** No app on this phone can show the file screen. */
    fun notAsked() = end(RestoreState.Failed(BackupCopy.UNREADABLE))

    /** The file screen closed, with the file the reader picked, or null when they went back. */
    fun picked(file: Uri?): Job? {
        if (file == null) return null.also { cancel() }
        // The vault locked while the reader was choosing, or the app was started again.
        val user = library.userId
        if (user == null || (owner != null && owner != user)) return null.also { end(RestoreState.Failed(BackupCopy.LOCKED)) }
        if (!isFor(user)) return null
        owner = user
        if (library.state.value !is LibraryState.Loaded) return null.also { end(RestoreState.Failed(BackupCopy.NOT_LOADED)) }
        return step(RestoreState.Reading) {
            val read = withContext(work) { read(file) }
            chosen = read
            RestoreState.NeedsPassphrase(read.name)
        }
    }

    private class RefusedFile(override val message: String) : Exception(message)

    private fun read(file: Uri): Chosen {
        val bytes = try {
            checkNotNull(resolver.openInputStream(file)).use { it.readUpTo(BackupRestorePlan.MAX_FILE_BYTES) }
        } catch (_: Exception) {
            throw RefusedFile(BackupCopy.UNREADABLE)
        } ?: throw RefusedFile(BackupCopy.TOO_LARGE)
        // A photo or a PDF is no damaged backup.
        val start = bytes.decodeToString(0, minOf(bytes.size, 64)).trimStart('\uFEFF', ' ', '\t', '\n', '\r')
        if (!start.startsWith('{')) throw BackupException(BackupException.Reason.NotABackup)
        return Chosen(name(file), bytes, EncryptedBackup.check(bytes))
    }

    /** Null when there is more. What the file screen says of a file's size may be wrong or missing. */
    private fun InputStream.readUpTo(limit: Int): ByteArray? {
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val count = read(buffer)
            if (count < 0) return out.toByteArray()
            if (out.size() + count > limit) return null
            out.write(buffer, 0, count)
        }
    }

    private fun name(file: Uri): String = try {
        resolver.query(file, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
    } catch (_: Exception) {
        null
    } ?: file.lastPathSegment.orEmpty()

    /** Opens the file, and empties [passphrase] before it returns. */
    fun open(passphrase: CharArray): Job? {
        val file = chosen
        try {
            if (file == null || state.value !is RestoreState.NeedsPassphrase) return null
            if (passphrase.isEmpty()) {
                mutableState.value = RestoreState.NeedsPassphrase(file.name, BackupException.Reason.PassphraseRequired.text)
                return null
            }
            // The step starts in this call, and takes its copy before it first waits.
            return step(RestoreState.Opening(file.name)) {
                val typed = passphrase.copyOf()
                val payload = try {
                    withContext(work) { backup() }.open(file.bytes, typed)
                } finally {
                    typed.fill('\u0000')
                }
                val opened = withContext(work) { BackupRestorePlan.read(payload, now()) { ensureActive() } }
                if (opened.notes.isEmpty()) throw RefusedFile(BackupCopy.EMPTY)
                // Says so now when the tags cannot be written.
                val matches = BackupRestorePlan.matchTags(opened.tags, checkNotNull(notes?.openStore).tags().map { it.name })
                plan = opened
                RestoreState.Review(BackupSummary(file.name, opened.notes.size, opened.tags.size, matches.count { it == null }, file.createdAt))
            }
        } finally {
            passphrase.fill('\u0000')
        }
    }

    /** Writes what the review showed. */
    fun confirm(): Job? {
        val (plan, review) = (plan ?: return null) to (state.value as? RestoreState.Review ?: return null)
        val notes = notes ?: return null
        return step(RestoreState.Restoring(review.summary)) {
            val held = checkNotNull(notes.held())
            val store = checkNotNull(notes.openStore)
            val (prepared, same) = withContext(work) {
                val prepared = PreparedRestore.prepare(plan, held) { ensureActive() }
                prepared to store.sameNotes(prepared, held)
            }
            ensureActive()
            val end = AtomicBoolean().also { writeEnd = it }
            notes.changeMany(
                { here ->
                    here.restoreBackup(prepared, same, now().toEpochMilli()) {
                        if (!end.compareAndSet(false, true)) throw CancellationException("The restore has ended")
                    }
                },
            ) { result ->
                // It is written. Whatever goes wrong from here on, the reader is not told otherwise. That is
                // so after a lock or a cancel that came too late, unless another restore has begun.
                if (writeEnd === end || state.value == RestoreState.Idle) {
                    drop()
                    mutableState.value = RestoreState.Done(result)
                }
            }
            library.deviceChanged()
            state.value
        }
    }

    /** Goes to [during], and from there to what [body] ends with. A step that was cancelled changes nothing. */
    private fun step(during: RestoreState, body: suspend CoroutineScope.() -> RestoreState): Job {
        mutableState.value = during
        return scope.launch(start = CoroutineStart.UNDISPATCHED) {
            val next = try {
                body()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                error
            } catch (_: OutOfMemoryError) {
                BackupException(BackupException.Reason.CouldNotDeriveKey)
            }
            ensureActive()
            if (state.value === during) mutableState.value = next as? RestoreState ?: failed(next as Exception)
        }.also { job = it }
    }

    /** What [error] leads to. All but a wrong passphrase, and a phone short of memory, end the restore. */
    private fun failed(error: Exception): RestoreState {
        val file = chosen
        if (file != null && error is BackupException &&
            (error.reason == BackupException.Reason.WrongPassphrase || error.reason == BackupException.Reason.CouldNotDeriveKey)
        ) {
            plan = null
            return RestoreState.NeedsPassphrase(file.name, error.reason.text)
        }
        drop()
        return RestoreState.Failed(
            when {
                error is BackupException -> error.reason.text
                error is RefusedFile -> error.message
                error is BackupRefusedException -> BackupCopy.refused(error)
                error is LocalStoreException && error.reason == LocalStoreException.Reason.DATABASE_BEHIND -> LibraryCopy.EDITING_OFF
                else -> BackupCopy.NOT_SAVED
            },
        )
    }

    /** Ends the restore wherever it is, and takes its last word off the screen. */
    fun cancel() = end(RestoreState.Idle)

    private fun end(state: RestoreState) {
        // Past its end the write can not be taken back any more, and "Nothing was restored" would be wrong.
        val isWritten = writeEnd?.compareAndSet(false, true) == false
        job?.cancel()
        job = null
        drop()
        mutableState.value = if (isWritten) RestoreState.Idle else state
    }

    private fun drop() {
        chosen = null
        plan = null
        writeEnd = null
    }

    /** What [user] sees of it: another account's restore is not theirs. */
    fun shownTo(user: LowercaseUuid, state: RestoreState): RestoreState = if (owner == null || owner == user) state else RestoreState.Idle
}
