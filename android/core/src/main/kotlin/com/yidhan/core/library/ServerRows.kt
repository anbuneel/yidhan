package com.yidhan.core.library

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.StoredNoteFields
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.intOrNull

// The rows a library pull reads, as PostgREST sends them (`ServerRows.swift`). Only the
// columns the library uses are read; others are ignored.

/** A row this build cannot check: a column of the wrong type, or an id that is not a UUID. The whole read fails. */
class MalformedRowException : Exception("A row from the server does not read")

/** One `notes` row. [fields] keeps the plaintext columns only so the read can refuse a row with text in them. */
data class ServerNoteRow(
    val id: LowercaseUuid,
    val userId: String?,
    val fields: StoredNoteFields,
    val pinned: Boolean = false,
    val deletedAt: String? = null,
    val createdAt: String? = null,
    val updatedAt: String? = null,
    val displayUpdatedAt: String? = null,
) {
    companion object {
        fun read(row: JsonObject) = ServerNoteRow(
            id = LowercaseUuid.parse(row.required("id")) ?: throw MalformedRowException(),
            userId = row.text("user_id"),
            fields = StoredNoteFields(
                title = row.text("title"),
                content = row.text("content"),
                encryptedPayload = row.text("encrypted_payload"),
                encryptionIv = row.text("encryption_iv"),
                encryptionVersion = row.value("encryption_version")?.let { it.takeUnless(JsonPrimitive::isString)?.intOrNull ?: throw MalformedRowException() },
                contentHash = row.text("content_hash"),
            ),
            pinned = row.value("pinned")?.let { it.takeUnless(JsonPrimitive::isString)?.booleanOrNull ?: throw MalformedRowException() } ?: false,
            deletedAt = row.text("deleted_at"),
            createdAt = row.text("created_at"),
            updatedAt = row.text("updated_at"),
            displayUpdatedAt = row.text("display_updated_at"),
        )
    }
}

/** One `tags` row. Tag names are plaintext by design (`CLAUDE.md`, Security invariants). */
data class ServerTagRow(
    val id: String,
    val name: String,
    val color: String? = null,
    val createdAt: String? = null,
    val updatedAt: String? = null,
) {
    companion object {
        fun read(row: JsonObject) =
            ServerTagRow(row.required("id"), row.required("name"), row.text("color"), row.text("created_at"), row.text("updated_at"))
    }
}

/** One `note_tags` row. */
data class ServerNoteTagRow(val noteId: String, val tagId: String) {
    companion object {
        fun read(row: JsonObject) = ServerNoteTagRow(row.required("note_id"), row.required("tag_id"))
    }
}

/** Everything one pull read. A pull that fails part way throws, so a half library is never shown as whole. */
data class PulledRows(
    val notes: List<ServerNoteRow>,
    val tags: List<ServerTagRow> = emptyList(),
    val noteTags: List<ServerNoteTagRow> = emptyList(),
)

/**
 * Reads a user's notes, tags and note-tag links. It has no way to write.
 *
 * Throws [com.yidhan.core.session.AuthGatewayException] when the server cannot be reached,
 * fails or refuses the session, [MalformedRowException] for a row that does not read, and
 * [com.yidhan.core.vault.VaultProcedureException] when the signed-in user is not the one asked for.
 */
fun interface NotePuller {
    suspend fun pull(userId: LowercaseUuid): PulledRows
}

private fun JsonObject.value(column: String): JsonPrimitive? = when (val value = get(column)) {
    null, JsonNull -> null
    is JsonPrimitive -> value
    else -> throw MalformedRowException()
}

private fun JsonObject.text(column: String): String? =
    value(column)?.let { if (it.isString) it.content else throw MalformedRowException() }

private fun JsonObject.required(column: String): String = text(column) ?: throw MalformedRowException()
