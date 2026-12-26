package com.yidhan.app.settings

import android.app.Activity
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import com.yidhan.core.export.ExportController
import com.yidhan.core.export.ExportFile
import com.yidhan.core.export.ExportState
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The system's file screen, asked for a new file with an export file's own name and type. */
internal class CreateExportFile : ActivityResultContract<ExportFile, Uri?>() {
    override fun createIntent(context: Context, input: ExportFile): Intent =
        ActivityResultContracts.CreateDocument(input.mimeType).createIntent(context, input.name)

    override fun parseResult(resultCode: Int, intent: Intent?): Uri? = intent?.data.takeIf { resultCode == Activity.RESULT_OK }
}

/**
 * Writes an export's files where the reader picks in the system's file screen, from memory
 * straight to that place. The app keeps no copy. A lock does not stop a write that has begun:
 * the reader chose that place, and half a file is no export.
 *
 * Lives as long as the app, so turning the phone while the file screen is open loses nothing.
 */
class ExportSaver(
    private val resolver: ContentResolver,
    private val exports: ExportController,
    private val scope: CoroutineScope,
    private val work: CoroutineContext = Dispatchers.IO,
) {
    private var asked: ExportFile? = null

    /** The file screen opens for [file]. */
    fun asking(file: ExportFile) {
        asked = file
    }

    /** No app on this phone can show the file screen. */
    fun notAsked() {
        asked?.let { exports.saveEnded(it, false) }
        asked = null
    }

    /** The file screen closed. [place] is the new, empty document there, or null when the reader went back. */
    fun picked(place: Uri?): Job? {
        val file = asked
        asked = null
        if (place == null) return null
        // The notes locked, or the app was restarted, while the reader was choosing: there is nothing to save.
        val isHeld = file != null && (exports.state.value as? ExportState.Ready)?.export?.files?.contains(file) == true
        return scope.launch {
            val worked = withContext(work) { if (isHeld) write(file, place) else false.also { deleteIfEmpty(place) } }
            if (file != null) exports.saveEnded(file, worked)
        }
    }

    private fun write(file: ExportFile, place: Uri): Boolean {
        var isOpen = false
        return try {
            // "t": the reader may have picked a longer file to replace.
            checkNotNull(resolver.openOutputStream(place, "wt")).use {
                isOpen = true
                file.writeTo(it)
            }
            true
        } catch (_: Exception) {
            // Half a file is no export. One that never opened may be an older file, still whole.
            if (isOpen) delete(place) else deleteIfEmpty(place)
            false
        }
    }

    /** Takes back the empty document the file screen made. A file with something in it is the reader's own. */
    private fun deleteIfEmpty(place: Uri) {
        val isEmpty = try {
            resolver.openInputStream(place)?.use { it.read() == -1 } == true
        } catch (_: Exception) {
            false
        }
        if (isEmpty) delete(place)
    }

    private fun delete(place: Uri) {
        try {
            DocumentsContract.deleteDocument(resolver, place)
        } catch (_: Exception) {
            // Some places refuse. The reader sees that the save did not work.
        }
    }
}
