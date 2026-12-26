package com.yidhan.core.notehtml

import com.yidhan.core.crypto.NoteValidation

/**
 * Which link targets the web keeps, so the editor keeps the same ones. The twin of the iPhone's
 * LinkHref.swift.
 *
 * A stored `href` went through two filters on the web: Tiptap's Link mark, which drops a link on
 * load unless `isAllowedUri` passes, and DOMPurify, which drops an `href` unless `IS_ALLOWED_URI`
 * passes, and trims it. A link the editor holds or makes must pass both, so a note it saves has
 * nothing the web would drop or change.
 *
 * This decides what may be stored, not what may open. [LinkPolicy] decides that and is stricter:
 * a relative or `ftp:` target is kept here and never opens.
 */
object LinkHref {
    private val tiptapProtocols = listOf("http", "https", "ftp", "ftps", "mailto", "tel", "callto", "sms", "cid", "xmpp")
    private val sanitizerProtocols = tiptapProtocols + "matrix"

    /** True when the web's editor and its sanitizer both keep this `href` unchanged. */
    fun isKeptByWeb(href: String): Boolean {
        // DOMPurify trims, so a stored target never starts or ends with white space.
        if (href.isEmpty() || NoteValidation.isEcmaScriptWhitespace(href.first()) || NoteValidation.isEcmaScriptWhitespace(href.last())) return false
        // Browsers disagree on `<` and `>` in an attribute: newer ones write `&lt;`, older ones
        // write them raw. Control characters have no place in a target.
        if (href.any { it == '<' || it == '>' || it < ' ' || it == '\u007F' }) return false
        return tiptapAllows(href) && matches(href, sanitizerProtocols, runHasDigits = false)
    }

    /**
     * Tiptap's `isAllowedUri`: without its white space, the target matches
     * `^(?:(?:http|https|ftp|ftps|mailto|tel|callto|sms|cid|xmpp):|[^a-z]|[a-z0-9+.\-]+(?:[^a-z+.\-:]|$))`
     * with the `i` flag. DOMPurify's `IS_ALLOWED_URI` adds `matrix` and has no digits in the last part.
     */
    fun tiptapAllows(href: String): Boolean = matches(href, tiptapProtocols, runHasDigits = true)

    /** Written out, because `(?i)` outside ASCII means one thing to JavaScript and another to Java. */
    private fun matches(href: String, protocols: List<String>, runHasDigits: Boolean): Boolean {
        val target = href.filterNot(::isLinkWhitespace)
        val scheme = target.substringBefore(':', missingDelimiterValue = "")
        if (protocols.any { it.length == scheme.length && it.indices.all { i -> scheme[i].asciiLowercase() == it[i] } }) return true
        if (target.isEmpty()) return false
        if (!target[0].isAsciiLetter()) return true
        for ((i, char) in target.withIndex()) {
            // The run may end early at a digit, which the class after it accepts.
            if (runHasDigits && i > 0 && char in '0'..'9') return true
            if (!char.isAsciiLetter() && char != '+' && char != '.' && char != '-') return char != ':'
        }
        return true
    }

    /**
     * Tiptap's `UNICODE_WHITESPACE_PATTERN`, which is DOMPurify's `ATTR_WHITESPACE` too. The range
     * U+2000 to U+2029 takes in dashes, curly quotes and the ellipsis, so those end a word when an
     * address is linked by itself.
     */
    internal fun isLinkWhitespace(char: Char): Boolean = when (char) {
        in '\u0000'..' ', '\u00A0', '\u1680', '\u180E', in '\u2000'..'\u2029', '\u205F', '\u3000' -> true
        else -> false
    }
}

internal fun Char.isAsciiLetter(): Boolean = this in 'a'..'z' || this in 'A'..'Z'
internal fun Char.asciiLowercase(): Char = if (this in 'A'..'Z') this + 32 else this
