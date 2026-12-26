package com.yidhan.app.library

import android.content.Context
import com.yidhan.app.backup.BackupRestorer
import com.yidhan.app.settings.ExportSaver
import com.yidhan.app.share.NoteSharer
import com.yidhan.core.backup.BackupWriter
import com.yidhan.core.backup.EncryptedBackup
import com.yidhan.core.crypto.Argon2Engine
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
    /** Loads a native library at its first use, so it is asked for off the main thread. */
    argon2: suspend () -> Argon2Engine,
    /** The notes on this device. Its [SyncedNotes.holds] says for whom. */
    val notes: SyncedNotes? = null,
) {
    val exports = ExportController(library, scope, account, { BackupWriter(argon2()) })
    val saver = ExportSaver(context.contentResolver, exports, scope)
    val restorer = BackupRestorer(context.contentResolver, library, notes, scope, { EncryptedBackup(argon2()) })
    val sharer = NoteSharer(context, library)
}
