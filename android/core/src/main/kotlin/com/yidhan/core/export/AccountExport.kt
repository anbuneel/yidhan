package com.yidhan.core.export

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.export.LibraryExporter.Limits
import com.yidhan.core.export.WebJson.appendJson
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryTag
import java.time.Instant
import java.time.ZoneId

/** What a full backup holds that the open library does not. These classes print nothing of what is in them. */
class AccountExportDetails(
    /** The name Google or GitHub gave, or null. */
    val displayName: String?,
    val email: String,
    /** Every tag of the account, also those on no note. */
    val tags: List<LibraryTag>,
    /** Every letter not taken back, ended ones too, newest first. */
    val letters: List<AccountLetter>,
)

/** One `note_shares` row, its times as the server wrote them. The letter's key is not in it, so it opens nothing. */
class AccountLetter(val noteId: String, val token: String, val expiresAt: String?, val createdAt: String)

/** Reads [AccountExportDetails] from the server, and writes nothing there. */
fun interface AccountExportReader {
    /** Throws `AuthGatewayException`, or `VaultProcedureException` when [userId] is not the one signed in. */
    suspend fun read(userId: LowercaseUuid): AccountExportDetails
}

/**
 * The web's "Full backup" (`exportFullAccountData` in `src/utils/exportImport.ts`,
 * `AccountExport.swift`), byte for byte: version 2 of the library JSON, with the account's name,
 * email, every tag and every letter's link. It is plain text, like the other exports.
 *
 * A locked note is left out and counted. An account with no note to write still gets its file.
 * A large library is split as the JSON export is, and each file has everything but the other
 * files' notes.
 */
object AccountExporter {
    /** Calls [checkCancelled] before each note; it stops the export by throwing. */
    fun export(
        notes: List<LibraryNote>,
        account: AccountExportDetails,
        exportedAt: Instant,
        zone: ZoneId = ZoneId.systemDefault(),
        limits: Limits = Limits.WEB,
        checkCancelled: () -> Unit = {},
        /** Of the files' names. */
        prefix: String = "yidhan-full-backup",
        extension: String = "json",
    ): LibraryExport {
        val exportable = notes.filter { it.opened != null }
        val stamp = WebJson.timestamp(exportedAt)
        val profile = buildString {
            append("{\n    \"displayName\": ").appendJsonOrNull(account.displayName)
            append(",\n    \"email\": ").appendJson(account.email).append("\n  }")
        }
        // A tag made on this phone may not be on the server yet.
        val tags = LibraryExporter.sorted(account.tags + exportable.flatMap { it.tags })
        val (open, close) = if (exportable.isEmpty()) "[" to "]" else "[\n" to "\n  ]"
        val split = FileSplit(
            head = "{\n  \"version\": 2,\n  \"exportedAt\": \"$stamp\",\n  \"profile\": $profile,\n  \"notes\": $open",
            separator = ",\n",
            tail = "$close,\n  \"tags\": ${LibraryExporter.tagsJson(tags)},\n  \"shareLinks\": ${lettersJson(account.letters, exportable)}\n}",
            limits,
        )
        for (note in exportable) {
            checkCancelled()
            split.add(LibraryExporter.noteJson(note, stamp))
        }
        return LibraryExport(
            split.files(prefix, extension, "application/json", exportedAt, zone),
            exportable.size, lockedCount = notes.size - exportable.size, letterCount = account.letters.size,
        )
    }

    /** A letter of a note that is locked, in the trash or has no title is "Untitled", as on the web. */
    private fun lettersJson(letters: List<AccountLetter>, notes: List<LibraryNote>): String {
        if (letters.isEmpty()) return "[]"
        val titles = notes.associate { it.id.value to it.opened?.text?.title }
        return letters.joinToString(",\n", "[\n", "\n  ]") { letter ->
            buildString {
                append("    {\n      \"noteTitle\": ").appendJson(titles[letter.noteId].orEmpty().ifEmpty { "Untitled" })
                append(",\n      \"noteId\": ").appendJson(letter.noteId)
                append(",\n      \"token\": ").appendJson(letter.token)
                append(",\n      \"expiresAt\": ").appendJsonOrNull(letter.expiresAt)
                append(",\n      \"createdAt\": ").appendJson(letter.createdAt).append("\n    }")
            }
        }
    }

    private fun StringBuilder.appendJsonOrNull(value: String?) = if (value == null) append("null") else appendJson(value)
}
