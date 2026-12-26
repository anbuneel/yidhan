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
