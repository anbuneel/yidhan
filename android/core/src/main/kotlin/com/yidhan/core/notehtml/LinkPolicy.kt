package com.yidhan.core.notehtml

/**
 * Which stored link targets the reader may open. The twin of the iPhone's LinkPolicy.swift.
 *
 * A note's `href` is untrusted input. Only `http`, `https`, `mailto` and `tel` open; anything
 * else renders as plain text and opens nothing. The rule is strict on purpose: a target that
 * a browser would quietly repair is refused rather than guessed at.
 *
 * - The scheme must be written exactly `http:`, `https:`, `mailto:` or `tel:`, in lower case.
 * - The whole target must be free of ASCII whitespace and control characters.
 * - `http` and `https` need `//` and a host, and hold no backslash, which browsers read as a
 *   slash. `mailto` and `tel` need something after the colon.
 *
 * The host is checked here and not by `java.net.URI`, which refuses addresses every browser
 * opens: `|` in a path, `_` or a non-ASCII letter in a host.
 */
object LinkPolicy {
    // The authority ends at the first `/`, `?` or `#`. In it: an optional user, a host (a name,
    // or an IPv6 address in brackets) and an optional port.
    private val web = Regex("https?://(?:[^/?#@]*@)?(?:\\[[0-9A-Fa-f:.]+]|[^/?#@:\\[\\]\"<>^`{|}]+)(?::[0-9]*)?(?:[/?#].*)?")
    private val other = Regex("(?:mailto|tel):.+")

    /** The target to open for a stored `href`, unchanged, or null when it must not open. */
    fun openable(href: String?): String? {
        if (href == null || href.any(::isRefused)) return null
        return href.takeIf { other.matches(it) || ('\\' !in it && web.matches(it)) }
    }

    /**
     * ASCII whitespace and control characters (C0, DEL, C1), plus Unicode line and paragraph
     * separators and the byte-order mark. None belongs in a link target.
     */
    private fun isRefused(char: Char): Boolean =
        char <= ' ' || char in '\u007F'..'\u009F' || char == '\u2028' || char == '\u2029' || char == '\uFEFF'
}
