package com.yidhan.core.library

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.ReadNote
import java.text.Collator
import java.time.Instant

data class LibraryTag(val id: String, val name: String, /** A name in the web's palette, or null. */ val color: String? = null)

/** One note in the library, decrypted in memory. */
data class LibraryNote(
    val id: LowercaseUuid,
    /** Null for a locked note, which is shown as a locked card and never opened. */
    val opened: Opened?,
    val pinned: Boolean = false,
    /** `display_updated_at`, or `updated_at` when that is missing, or the creation date. */
    val editedAt: Instant? = null,
    val tags: List<LibraryTag> = emptyList(),
    val createdAt: Instant? = null,
) {
    data class Opened(val text: NoteText, val preview: NotePreview) {
        constructor(text: NoteText) : this(text, NotePreview.of(text))

        /** Never prints the note. */
        override fun toString() = "Opened"
    }

    companion object {
        /** `compareNotes` with the default sort: newest edit first, then by id. */
        val newestEditFirst: Comparator<LibraryNote> =
            compareByDescending<LibraryNote> { it.editedAt ?: Instant.EPOCH }.thenBy { it.id.value }
    }
}

/**
 * Turns pulled rows into the library (`LibraryBuilder` in `LibraryNote.swift`). The rules are
 * in `CLAUDE.md`, "Encrypted reads fail closed":
 *
 * - One plaintext row anywhere, in the trash included, fails the whole read.
 * - A row whose ciphertext does not open is a locked note.
 * - A row for another user is never decrypted. Row-level security should make it impossible;
 *   one that arrives is checked for plaintext and then shown locked.
 * - A note in the trash is checked, left out and never decrypted. Only [faded] opens it.
 */
object LibraryBuilder {
    /**
     * Throws [com.yidhan.core.crypto.PlaintextNoteException], and
     * [com.yidhan.core.crypto.KeyWipedException] when a lock wipes [keys] before or while this
     * runs: no note may come out locked because the vault is.
     */
    fun build(rows: PulledRows, keys: MasterKey, userId: LowercaseUuid): List<LibraryNote> {
        // All of them first, so a plaintext row stops the read before anything is decrypted.
        for (row in rows.notes) NoteCipher.requireEncrypted(row.fields, row.id)

        return rows.notes.filter { it.deletedAt.isNullOrEmpty() }.associateBy { it.id }.values.map(reader(rows, keys, userId))
            .sortedWith(LibraryNote.newestEditFirst)
    }

    /** The notes in the trash, the last one deleted first, by the rules of [build]. */
    fun faded(rows: PulledRows, keys: MasterKey, userId: LowercaseUuid): List<FadedNote> {
        for (row in rows.notes) NoteCipher.requireEncrypted(row.fields, row.id)
        val read = reader(rows, keys, userId)
        return rows.notes.mapNotNull { row -> LibraryTime.parse(row.deletedAt)?.let { FadedNote(read(row), it) } }
            .sortedWith(compareByDescending<FadedNote> { it.deletedAt }.thenBy { it.note.id.value })
    }

    /** Every tag, by name. */
    fun tags(rows: List<ServerTagRow>): List<LibraryTag> = byName(rows.map { LibraryTag(it.id, it.name, it.color) })

    /** By name, as the web's `localeCompare`. */
    fun byName(tags: Collection<LibraryTag>): List<LibraryTag> =
        Collator.getInstance().let { names -> tags.distinctBy { it.id }.sortedWith { a, b -> names.compare(a.name, b.name) } }

    private fun reader(rows: PulledRows, keys: MasterKey, userId: LowercaseUuid): (ServerNoteRow) -> LibraryNote {
        val tags = tags(rows.tags)
        val tagsByNote = rows.noteTags.groupBy({ it.noteId.lowercase() }, { it.tagId })
        return { row ->
            val isOwn = row.userId?.let(LowercaseUuid::parse) == userId
            val read = if (isOwn) NoteCipher.read(row.fields, row.id, userId, keys) else ReadNote.Locked
            LibraryNote(
                id = row.id,
                opened = (read as? ReadNote.Opened)?.let { LibraryNote.Opened(it.text) },
                pinned = row.pinned,
                editedAt = LibraryTime.parse(row.displayUpdatedAt) ?: LibraryTime.parse(row.updatedAt) ?: LibraryTime.parse(row.createdAt),
                tags = tagsByNote[row.id.value]?.let { ids -> tags.filter { it.id in ids } }.orEmpty(),
                createdAt = LibraryTime.parse(row.createdAt),
            )
        }
    }
}
