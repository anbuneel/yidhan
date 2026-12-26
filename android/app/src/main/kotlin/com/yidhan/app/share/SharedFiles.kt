package com.yidhan.app.share

import android.content.ClipData
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.FileNotFoundException
import java.io.IOException
import java.util.UUID

/**
 * Hands one file to the app the reader picks in the share sheet, from memory. It is never
 * written to this app's storage.
 *
 * There is one file at a time. It goes when another is shared and when the notes are cleared: a
 * lock or a sign-out. The app that got it has to have read it by then, as mail and chat apps do
 * when they attach it.
 *
 * Not exported: only an app holding the grant from [shareIntent] can read it.
 */
class SharedFiles : ContentProvider() {
    private class Shared(val id: String, val name: String, val type: String, val bytes: ByteArray)

    override fun onCreate() = true

    private fun shared(uri: Uri): Shared? = current?.takeIf { uri.lastPathSegment == it.id }

    override fun getType(uri: Uri): String? = shared(uri)?.type

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? {
        val file = shared(uri) ?: return null
        val columns = (projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE))
            .filter { it == OpenableColumns.DISPLAY_NAME || it == OpenableColumns.SIZE }
        return MatrixCursor(columns.toTypedArray(), 1).apply {
            addRow(columns.map { if (it == OpenableColumns.SIZE) file.bytes.size else file.name })
        }
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val file = shared(uri)
        if (file == null || mode != "r") throw FileNotFoundException()
        return openPipeHelper(uri, file.type, null, file.bytes) { output, _, _, _, bytes ->
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(output).use { it.write(bytes) }
            } catch (_: IOException) {
                // The other app stopped reading.
            }
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?) = 0
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0

    companion object {
        @Volatile private var current: Shared? = null

        /** Holds the file for sharing, and returns the system share sheet for it. */
        fun shareIntent(context: Context, name: String, type: String, bytes: ByteArray): Intent {
            val file = Shared(UUID.randomUUID().toString(), name, type, bytes)
            current = file
            val uri = Uri.Builder().scheme("content").authority("${context.packageName}.shared").appendPath(file.id).build()
            val send = Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // The grant follows the clip.
            send.clipData = ClipData.newRawUri(null, uri)
            return Intent.createChooser(send, null)
        }

        /** Lets the file go. */
        fun clear() {
            current = null
        }
    }
}
