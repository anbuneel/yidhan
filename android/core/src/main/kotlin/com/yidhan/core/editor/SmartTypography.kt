package com.yidhan.core.editor

/**
 * The web's Smart typography (`src/editor/SmartTypography.ts`), which is on by default there. Text just
 * typed can turn into another character: the first rule that matches the text before the caret wins.
 *
 * - `...` becomes `…`, and `--` becomes `—`.
 * - `"` and `'` open at the start of a paragraph, or after a space, `(`, `[` or `{`. Anywhere else they close.
 *
 * It runs on typed text only, never on a paste, on text already there, on a word still being composed, in code or beside it.
 */
internal object SmartTypography {
    /** What replaces the text from [start], a place in the text given to [match], up to the caret. */
    class Match(val start: Int, val text: String)

    private class Rule(val typed: String, val becomes: String, val opens: Boolean = false)

    private val rules = listOf(Rule("...", "…"), Rule("--", "—"), Rule("\"", "“", opens = true), Rule("\"", "”"), Rule("'", "‘", opens = true), Rule("'", "’"))
    private val OPENS_AFTER = Regex("[${PasteMarkRules.SPACE}(\\[{]")

    /** [before] is the paragraph's text up to the caret, and a hard break in it is a `\n`. */
    fun match(before: String): Match? {
        for (rule in rules) {
            if (!before.endsWith(rule.typed)) continue
            val start = before.length - rule.typed.length
            // Tiptap reads a hard break as nothing when it looks the match up in the note, so a quote after one closes.
            if (rule.opens && start > 0 && (before[start - 1] == '\n' || !OPENS_AFTER.matches(before.substring(start - 1, start)))) continue
            return Match(start, rule.becomes)
        }
        return null
    }
}
