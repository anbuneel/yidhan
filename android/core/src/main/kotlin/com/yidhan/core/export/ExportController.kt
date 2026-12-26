package com.yidhan.core.export

import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.vault.VaultProcedureException
import java.time.Instant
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

/** What the reader can export. All three are plain text. */
enum class ExportFormat { JSON, MARKDOWN, FULL_BACKUP }

sealed interface ExportState {
    data object Idle : ExportState
    data class Preparing(val format: ExportFormat) : ExportState

    /** The files wait for the reader to save each one. */
    data class Ready(
        val format: ExportFormat,
        val export: LibraryExport,
        val saved: Set<ExportFile> = emptySet(),
        /** The last save did not work. */
        val saveFailed: Boolean = false,
    ) : ExportState

    /** The export could not be made. */
    data class Failed(
        val format: ExportFormat,
        /** A full backup reads the server, and there was no connection. */
        val isOffline: Boolean = false,
    ) : ExportState
}

/** Builds the files of one format. Only a full backup has an `account`. The last argument stops it by throwing. */
typealias ExportBuilder = (ExportFormat, List<LibraryNote>, AccountExportDetails?, Instant, () -> Unit) -> LibraryExport

/**
 * Builds one export of the open library (`ExportController.swift`) and holds it, in memory
 * only, until the reader has saved it or left. A new one takes the place of the last.
 *
 * The files go in the same call that clears the library: lock, auto-lock, sign-out, or a read
 * that failed closed. A build still running then is cancelled, with its read of the server, and
 * its result dropped. A refresh does not stop it: the export holds the notes as they were when
 * it was asked for.
 *
 * On [scope]'s one thread, like [Library].
 */
class ExportController(
    private val library: Library,
    private val scope: CoroutineScope,
    /** Null when the build has no Supabase project. */
    private val account: AccountExportReader?,
    private val work: CoroutineContext = Dispatchers.Default,
    private val now: () -> Instant = Instant::now,
    private val build: ExportBuilder = ::buildExport,
) {
    private val mutableState = MutableStateFlow<ExportState>(ExportState.Idle)
    val state: StateFlow<ExportState> = mutableState.asStateFlow()

    private var building: Job? = null

    init {
        library.onCleared(::stop)
    }

    /**
     * Starts an export of the notes on screen, in place of any before it. Notes that are still
     * loading, or did not load, are a failure the reader sees. A locked vault does nothing.
     */
    fun prepare(format: ExportFormat): Job? {
        stop()
        val user = library.userId ?: return null
        val notes = when (val shown = library.state.value) {
            is LibraryState.Loaded -> shown.notes
            LibraryState.Idle -> return null
            LibraryState.Loading, is LibraryState.Failed -> {
                mutableState.value = ExportState.Failed(format)
                return null
            }
        }
        val time = now()
        mutableState.value = ExportState.Preparing(format)
        return scope.launch(start = CoroutineStart.LAZY) {
            val result = try {
                withContext(work) {
                    // First, and whole: a full backup that lacks a part must not look complete.
                    val details = if (format == ExportFormat.FULL_BACKUP) checkNotNull(account).read(user) else null
                    ExportState.Ready(format, build(format, notes, details, time) { ensureActive() })
                }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                ended(format, error)
            }
            // Stopped while the result was on its way here: it is dropped.
            ensureActive()
            mutableState.value = result
        }.also {
            building = it
            it.start()
        }
    }

    private fun ended(format: ExportFormat, error: Exception): ExportState {
        val reason = (error as? AuthGatewayException)?.reason
        // The account is not signed in any more. The library's own read finds that out too, and leaves.
        if (reason == AuthGatewayException.Reason.SESSION_REJECTED || error is VaultProcedureException) {
            library.load()
            return ExportState.Idle
        }
        return ExportState.Failed(format, isOffline = reason == AuthGatewayException.Reason.NETWORK)
    }

    /** Lets the files go, and stops a build that is running. */
    fun stop() {
        building?.cancel()
        building = null
        mutableState.value = ExportState.Idle
    }

    /** What became of saving [file]. Ignored for a file of an export that is gone. */
    fun saveEnded(file: ExportFile, worked: Boolean) {
        val ready = state.value as? ExportState.Ready ?: return
        if (file !in ready.export.files) return
        mutableState.value = ready.copy(saved = if (worked) ready.saved + file else ready.saved, saveFailed = !worked)
    }
}

private fun buildExport(
    format: ExportFormat,
    notes: List<LibraryNote>,
    account: AccountExportDetails?,
    time: Instant,
    checkCancelled: () -> Unit,
): LibraryExport = when (format) {
    ExportFormat.JSON -> LibraryExporter.export(notes, time, checkCancelled = checkCancelled)
    ExportFormat.MARKDOWN -> MarkdownExporter.export(notes, time, checkCancelled = checkCancelled)
    ExportFormat.FULL_BACKUP -> AccountExporter.export(notes, checkNotNull(account), time, checkCancelled = checkCancelled)
}
