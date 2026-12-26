package com.yidhan.core.backup

import com.yidhan.core.crypto.EncryptedNote
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.crypto.NoteValidationException
import com.yidhan.core.crypto.ValidatedNote
import com.yidhan.core.crypto.isUnpairedSurrogateAt
import com.yidhan.core.crypto.parseUtf8Json
import com.yidhan.core.export.LibraryExporter
import com.yidhan.core.library.TagRules
import com.yidhan.core.notehtml.HtmlSanitizer
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.vault.numberValue
import com.yidhan.core.vault.stringValue
import java.time.Instant
import java.util.Locale
import java.util.UUID
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** The importer's rules refuse the file. [message] is the web's, and holds nothing from the file. */
class BackupRefusedException(override val message: String) : Exception(message)

/**
 * What a restore will write, read from an opened backup by the web importer's rules
 * (`BackupRestorePlan.swift`; `parseImportedJSON` in `src/utils/exportImport.ts`, `importFile` in
 * `src/utils/importFile.ts`). `web-backup-restore.json` holds what the web makes of a set of files,
 * and this gives the same.
 *
 * The web refuses some files only after it has written part of them. Here every check comes first.
 */
class BackupRestorePlan private constructor(val notes: List<Note>, val tags: List<Tag>) {
    class Note internal constructor(
        val title: String,
        /** Sanitized. */
        val content: String,
        /** The [Tag.key] of each of the file's tags it has. */
        val tagKeys: List<String>,
        val pinned: Boolean,
        /** Never after now, and never after [updatedAt]. */
        val createdAt: Instant,
        val updatedAt: Instant,
        /** The file gives the date it was created. If not, [createdAt] is the time of the restore. */
        internal val hasDate: Boolean,
    ) {
        /** Never prints the note. */
        override fun toString() = "BackupRestorePlan.Note"
    }

    data class Tag(
        /** The name as the file's notes use it, cut to 20 characters. */
        val key: String,
        /** The name a new tag gets: [key] trimmed again. */
        val name: String,
        val color: String,
    )

    companion object {
        /** `MAX_IMPORT_FILE_SIZE`. The web's import screen and the iPhone refuse a larger file unopened. */
        val MAX_FILE_BYTES = LibraryExporter.Limits.WEB.maxBytes

        private val MAX_NOTES = LibraryExporter.Limits.WEB.maxNotes
        private const val MAX_TITLE_READ = 500

        /** Takes a while for a large file. Calls [checkCancelled] before each note; it stops the read by throwing. */
        fun read(payload: ByteArray, now: Instant, checkCancelled: () -> Unit = {}): BackupRestorePlan {
            val parsed = parseUtf8Json(payload) ?: refuse("Invalid JSON format")
            // To JavaScript an array is an object too. It fails at what it lacks.
            fun fields(value: JsonElement) = value as? JsonObject ?: JsonObject(emptyMap()).takeIf { value is JsonArray }

            val root = fields(parsed) ?: refuse("Invalid export format: expected an object")
            if (root["version"].numberValue.let { it != 1.0 && it != 2.0 }) refuse("Invalid or unsupported export version")
            val rawNotes = root["notes"] as? JsonArray ?: refuse("Invalid export format: notes must be an array")
            if (rawNotes.size > MAX_NOTES) refuse("Too many notes: maximum $MAX_NOTES allowed")
            // The whole file has the right form before any note is worked on.
            val noteFields = rawNotes.mapIndexed { index, raw ->
                val fields = fields(raw) ?: refuse("Note at index $index is invalid")
                if (fields["title"].stringValue == null) refuse("Note at index $index has invalid title")
                if (fields["content"].stringValue == null) refuse("Note at index $index has invalid content")
                fields
            }
            val tags = (root["tags"] as? JsonArray).orEmpty().mapIndexed { index, raw ->
                val fields = fields(raw) ?: refuse("Tag at index $index is invalid")
                val name = TagRules.trimmed(fields["name"].stringValue.orEmpty()).ifEmpty { refuse("Tag at index $index has invalid name") }
                val key = name.cut(TagRules.MAX_NAME_LENGTH)
                Tag(key, TagRules.trimmed(key), fields["color"].stringValue?.takeIf { it in TagRules.COLORS } ?: TagRules.DEFAULT_COLOR)
            }
            val keys = tags.mapTo(mutableSetOf()) { it.key }
            return BackupRestorePlan(
                noteFields.map {
                    checkCancelled()
                    note(it, keys, Instant.ofEpochMilli(now.toEpochMilli()))
                },
                tags,
            )
        }

        private fun note(fields: JsonObject, tagKeys: Set<String>, now: Instant): Note {
            fun date(name: String) = fields[name].stringValue?.let { ImportedDate.parse(it) }?.takeIf { it <= now }
            val created = date("createdAt")
            val title = fields["title"].stringValue.orEmpty().cut(MAX_TITLE_READ)
            val content = sanitized(fields["content"].stringValue.orEmpty().cut())
            try {
                NoteValidation.checkContentLength(content)
                return Note(
                    NoteValidation.validatedTitle(title),
                    // Twice, as on the web.
                    sanitized(content),
                    (fields["tags"] as? JsonArray).orEmpty().mapNotNull { it.stringValue?.cut(TagRules.MAX_NAME_LENGTH) }.filter { it in tagKeys },
                    pinned = fields["pinned"].let { it is JsonPrimitive && it !is JsonNull && !it.isString && it.content == "true" },
                    createdAt = created ?: now,
                    updatedAt = maxOf(created ?: now, date("updatedAt") ?: now),
                    hasDate = created != null,
                )
            } catch (error: NoteValidationException) {
                refuse(
                    if (error.reason == NoteValidationException.Reason.TITLE_TOO_LONG) "Title must be less than ${NoteValidation.MAX_TITLE_LENGTH} characters"
                    else "Content must be less than ${NoteValidation.MAX_CONTENT_LENGTH} characters",
                )
            }
        }

        private fun sanitized(html: String): String = try {
            HtmlSanitizer.sanitize(html)
        } catch (_: StackOverflowError) {
            // Thousands of elements inside each other. Nothing goes in unsanitized.
            refuse("A note's text could not be read")
        }

        /**
         * `slice(0, length)`. Half an emoji becomes U+FFFD, here and where the file has one: the web
         * can write it, and a note that holds it would read as locked on the phones.
         */
        private fun String.cut(length: Int = Int.MAX_VALUE): String {
            val cut = take(length)
            if (cut.indices.none(cut::isUnpairedSurrogateAt)) return cut
            return String(CharArray(cut.length) { if (cut.isUnpairedSurrogateAt(it)) '\uFFFD' else cut[it] })
        }

        /**
         * For each of the file's [tags], the index in [existing] of the account's tag it is, or null
         * for one to make. As `importFile` decides: by [Tag.key], in any letter case. Throws
         * [BackupRefusedException] for a new tag whose name is taken, where the web stops halfway.
         */
        fun matchTags(tags: List<Tag>, existing: List<String>): List<Int?> {
            fun lowered(name: String) = name.lowercase(Locale.ROOT)
            val names = existing.map(::lowered)
            val taken = names.toMutableSet()
            return tags.map { tag ->
                names.indexOf(lowered(tag.key)).takeIf { it >= 0 } ?: run {
                    if (!taken.add(lowered(tag.name))) refuse("A tag with this name already exists")
                    null
                }
            }
        }

        private fun refuse(message: String): Nothing = throw BackupRefusedException(message)
    }
}

/**
 * A [BackupRestorePlan] encrypted for one account, each note under an id of its own. Only [prepare]
 * makes one, so nothing readable reaches the store.
 */
class PreparedRestore private constructor(val userId: LowercaseUuid, val notes: List<Note>, val tags: List<BackupRestorePlan.Tag>) {
    class Note internal constructor(
        val id: LowercaseUuid,
        val encrypted: EncryptedNote,
        val pinned: Boolean,
        /** Milliseconds since 1970, like [updatedAt]. */
        val createdAt: Long,
        val updatedAt: Long,
        /** The file says when it was created. */
        val hasDate: Boolean,
        val tagKeys: List<String>,
    )

    companion object {
        /** Throws `KeyWipedException` when the vault locks meanwhile. Calls [checkCancelled] before each note; it stops this by throwing. */
        fun prepare(plan: BackupRestorePlan, held: HeldKeys, checkCancelled: () -> Unit = {}) = PreparedRestore(
            held.userId,
            plan.notes.map { note ->
                checkCancelled()
                val id = LowercaseUuid(UUID.randomUUID())
                Note(
                    id, NoteCipher.encrypt(ValidatedNote(note.title, note.content), id, held.userId, held.keys),
                    note.pinned, note.createdAt.toEpochMilli(), note.updatedAt.toEpochMilli(), note.hasDate, note.tagKeys,
                )
            },
            plan.tags,
        )
    }
}
