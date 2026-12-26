package com.yidhan.core.export

import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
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

sealed interface ExportState {
    data object Idle : ExportState
    data object Preparing : ExportState

    /** The files wait for the reader to save each one. */
    data class Ready(
        val export: LibraryExport,
        val saved: Set<ExportFile> = emptySet(),
        /** The last save did not work. */
        val saveFailed: Boolean = false,
    ) : ExportState

    /** The export could not be made. */
    data object Failed : ExportState
}

/**
 * Builds one export of the open library (`ExportController.swift`) and holds it, in memory
 * only, until the reader has saved it or left.
 *
 * The files go in the same call that clears the library: lock, auto-lock, sign-out, or a read
 * that failed closed. A build still running then is cancelled and its result dropped. A
 * refresh does not stop it: the export holds the notes as they were when it was asked for.
 *
 * On [scope]'s one thread, like [Library].
 */
class ExportController(
    private val library: Library,
    private val scope: CoroutineScope,
    private val work: CoroutineContext = Dispatchers.Default,
    private val now: () -> Instant = Instant::now,
    private val build: (List<LibraryNote>, Instant, () -> Unit) -> LibraryExport = { notes, time, check ->
        LibraryExporter.export(notes, time, checkCancelled = check)
    },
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
    fun prepare(): Job? {
        stop()
        val notes = when (val shown = library.state.value) {
            is LibraryState.Loaded -> shown.notes
            LibraryState.Idle -> return null
            LibraryState.Loading, is LibraryState.Failed -> {
                mutableState.value = ExportState.Failed
                return null
            }
        }
        val time = now()
        mutableState.value = ExportState.Preparing
        return scope.launch(start = CoroutineStart.LAZY) {
            val result = try {
                withContext(work) { ExportState.Ready(build(notes, time) { ensureActive() }) }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                ExportState.Failed
            }
            // Stopped while the result was on its way here: it is dropped.
            ensureActive()
            mutableState.value = result
        }.also {
            building = it
            it.start()
        }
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
