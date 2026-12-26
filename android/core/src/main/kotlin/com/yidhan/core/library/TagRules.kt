package com.yidhan.core.library

import com.yidhan.core.crypto.NoteValidation
import java.util.Locale

enum class TagNameProblem {
    EMPTY,

    /** Over 20 characters after the trim, counted as JavaScript counts them. The server checks it too. */
    TOO_LONG,

    /** Another tag has this name, in any letter case. */
    TAKEN,
}

/** The rules for a tag, as the web checks them before it writes (`src/services/offlineTags.ts`, `TagRules.swift`). */
object TagRules {
    const val MAX_NAME_LENGTH = 20

    /** The keys of `TAG_COLORS` in `src/types.ts`. No screen shows a colour now, but the tables still hold one. */
    val COLORS = setOf("terracotta", "gold", "forest", "stone", "indigo", "clay", "sage", "plum")

    /** What a new tag gets. */
    const val DEFAULT_COLOR = "stone"

    /** The name as stored. */
    fun trimmed(name: String): String = NoteValidation.ecmaScriptTrim(name)

    /** Why the [trimmed] name cannot be used, or null. [others] are the names of every other tag. */
    fun problem(trimmed: String, others: Collection<String>): TagNameProblem? = when {
        trimmed.isEmpty() -> TagNameProblem.EMPTY
        trimmed.length > MAX_NAME_LENGTH -> TagNameProblem.TOO_LONG
        others.any { lowered(it) == lowered(trimmed) } -> TagNameProblem.TAKEN
        else -> null
    }

    private fun lowered(name: String) = name.lowercase(Locale.ROOT)
}

/** The library's tag filter (`useVisibleNoteSearch`): a note shows when it has every chosen tag. */
object TagFilter {
    fun apply(notes: List<LibraryNote>, chosen: List<LibraryTag>): List<LibraryNote> {
        if (chosen.isEmpty()) return notes
        val ids = chosen.map { it.id }
        return notes.filter { note -> note.tags.map { it.id }.containsAll(ids) }
    }

    /** `formatTagList` in `ChapteredLibrary.tsx`: "Journal, Work and Home". */
    fun scope(chosen: List<LibraryTag>): String {
        val names = chosen.map { it.name }
        return if (names.size < 2) names.joinToString() else names.dropLast(1).joinToString() + " and " + names.last()
    }
}

/** The words of the tag screens (`TagCopy` in `TagRules.swift`), from the web's tag dialog and filter row. */
object TagCopy {
    const val TAGS = "Tags"
    const val ADD = "Add tag"
    const val NONE = "No tags yet"
    const val CREATE_NEW = "Create new tag"
    const val DONE = "Done"

    const val NEW = "New tag"
    const val EDIT = "Edit tag"
    const val NAME = "Tag name"
    const val CREATE = "Create tag"
    const val SAVE = "Save changes"
    const val DELETE = "Delete tag"
    const val CANCEL = "Cancel"
    const val SAVE_FAILED = "Failed to save tag. Please try again."
    const val DELETE_FAILED = "Failed to delete tag. Please try again."

    const val ALL_NOTES = "All notes"
    const val FILTER_ADD = "+ Tag"
    const val SEARCH_ALL = "Search all notes"

    fun problem(problem: TagNameProblem) = when (problem) {
        TagNameProblem.EMPTY -> "Tag name is required"
        TagNameProblem.TOO_LONG -> "Tag name must be 20 characters or less"
        TagNameProblem.TAKEN -> "A tag with this name already exists"
    }

    /** The open note's tags as one line. */
    fun line(tags: List<LibraryTag>) = tags.joinToString(" · ") { it.name }

    /** A search under a tag filter that finds nothing. */
    fun nothingIn(chosen: List<LibraryTag>, query: String) =
        "Nothing in ${TagFilter.scope(chosen)} matches “${NoteValidation.ecmaScriptTrim(query)}”."
}
