package com.yidhan.core.editor

/**
 * Text typed at the start of a paragraph that makes a block of it: the web's input rules (Tiptap's
 * Blockquote, CodeBlock and HorizontalRule). Return can be the last character, in place of a space.
 *
 * The patterns spell out `\\s`: it is not the same to JavaScript, the JVM and Android.
 */
internal enum class BlockRule(private val pattern: Regex) {
    /** `> `: the paragraph goes into a quote. */
    QUOTE(Regex("[${PasteMarkRules.SPACE}]*>[${PasteMarkRules.SPACE}]")),

    /** Three backticks or tildes and a space: a code block. A language between them is not kept, as the web's sanitizer drops it. */
    CODE(Regex("(?:```|~~~)[a-z]*[${PasteMarkRules.SPACE}]")),

    /** Three dashes, or a dash that smart typography made and one more, or `___ ` or `*** `: a rule before the paragraph. */
    RULE(Regex("---|\u2014-|(?:___|\\*\\*\\*)[${PasteMarkRules.SPACE}]"));

    companion object {
        /** No longer text is looked at. */
        const val LONGEST = 64

        fun matching(text: String): BlockRule? = if (text.length > LONGEST) null else entries.firstOrNull { it.pattern.matches(text) }
    }
}
