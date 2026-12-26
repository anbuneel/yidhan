package com.yidhan.app.library

import android.content.Context
import com.yidhan.app.settings.ExportSaver
import com.yidhan.app.share.NoteSharer
import com.yidhan.core.export.AccountExportReader
import com.yidhan.core.export.ExportController
import com.yidhan.core.library.Library
import com.yidhan.core.settings.AppSettings
import kotlinx.coroutines.CoroutineScope

/** What the library's screens use beside [library]. Lives as long as it does, so turning the phone loses nothing. */
class LibraryTools(
    context: Context,
    library: Library,
    val settings: AppSettings,
    scope: CoroutineScope,
    account: AccountExportReader?,
    /** The notes on this device. Its [SyncedNotes.holds] says for whom. */
    val notes: SyncedNotes? = null,
) {
    val exports = ExportController(library, scope, account)
    val saver = ExportSaver(context.contentResolver, exports, scope)
    val sharer = NoteSharer(context, library)
}
