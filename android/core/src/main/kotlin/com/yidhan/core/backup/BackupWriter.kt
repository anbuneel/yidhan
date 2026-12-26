package com.yidhan.core.backup

import com.yidhan.core.crypto.Argon2Engine
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.export.AccountExportDetails
import com.yidhan.core.export.AccountExporter
import com.yidhan.core.export.LibraryExport
import com.yidhan.core.export.LibraryExporter.Limits
import com.yidhan.core.library.LibraryNote
import java.time.Instant
import java.time.ZoneId

/**
 * The `.yidhan` files of a library (`AccountBackup.swift`): the web's version 2 account export,
 * sealed with a passphrase the reader chose.
 *
 * - The importer reads neither the account's name and email nor its letters, so they are written
 *   empty, as on the iPhone. No server is asked for them.
 * - A sealed file stays within the 10 MB the web's import screen takes, and has at most 1,000
 *   notes. A larger library is split. Each file is sealed on its own and restores on its own.
 * - A locked note is left out and counted. With no note to write there is no file.
 */
class BackupWriter internal constructor(private val backup: EncryptedBackup) {
    constructor(engine: Argon2Engine) : this(EncryptedBackup(engine))

    /** Runs Argon2id once for each file. Calls [checkCancelled] before each note and each file; it stops the backup by throwing. */
    internal suspend fun write(
        notes: List<LibraryNote>,
        passphrase: PassphraseBytes,
        exportedAt: Instant,
        zone: ZoneId = ZoneId.systemDefault(),
        /** Of a sealed file. */
        limits: Limits = Limits.WEB,
        checkCancelled: () -> Unit = {},
    ): LibraryExport {
        val locked = notes.count { it.opened == null }
        if (locked == notes.size) return LibraryExport(emptyList(), 0, locked)
        val readable = AccountExporter.export(
            notes, NO_DETAILS, exportedAt, zone, limits.copy(maxBytes = EncryptedBackup.maxPayloadBytes(limits.maxBytes)), checkCancelled,
            prefix = "yidhan-backup", extension = EncryptedBackup.FILE_EXTENSION.drop(1),
        )
        val sealed = readable.files.map { file ->
            checkCancelled()
            // No type of its own: with another one the file screen adds that type's extension to the name.
            file.with(backup.create(file.bytes(), passphrase), mimeType = "application/octet-stream")
        }
        return LibraryExport(sealed, readable.noteCount, readable.lockedCount)
    }

    private companion object {
        val NO_DETAILS = AccountExportDetails(displayName = null, email = "", tags = emptyList(), letters = emptyList())
    }
}
