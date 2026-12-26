package com.yidhan.core.letters

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteValidation.ecmaScriptTrim
import com.yidhan.core.crypto.NoteValidation.isEcmaScriptWhitespace

/**
 * The link: `<origin>/s/<token>[/<slug>]#k=<43 characters>` (`buildShareUrl` in
 * `src/components/ShareModal.tsx`, `src/utils/shareRoute.ts`).
 *
 * The whole link opens the letter. Give it to the reader's share sheet or clipboard, never to
 * a request or a log.
 */
object LetterLink {
    /** What a link opens: the token to fetch with, and the key, which stays on the phone. */
    class Parsed internal constructor(val token: LetterToken, val key: LetterKey)

    /**
     * Where every letter opens: the web app's own address. Not a build setting, so no build can make a
     * link to another host, which would get the key from whoever opens it.
     */
    const val ORIGIN = "https://yidhan.vercel.app"

    private const val SLUG_LENGTH = 60

    /** The token, then the end of the path or a slash and anything. */
    private val PATH = Regex("/s/([A-Za-z0-9_-]{22})(?:/.*)?", RegexOption.DOT_MATCHES_ALL)

    /**
     * Builds the link. A null [slugTitle] leaves the slug out. A title with nothing to put in
     * a slug still gets its slash, as on the web. Throws [KeyWipedException] for a wiped key.
     */
    fun build(origin: String, token: LetterToken, key: LetterKey, slugTitle: String?): String {
        val slug = slugTitle?.let { "/" + slug(it) }.orEmpty()
        return "$origin/s/${token.value}$slug#k=${key.fragmentText()}"
    }

    /**
     * Reads a link as the web does, without its session storage: null unless both the token
     * and the key are there and exact. Nothing is decrypted.
     *
     * [path] and [fragment] are still percent-encoded, as `Uri.encodedPath` and
     * `Uri.encodedFragment` give them, the fragment without its `#`. The host is not checked:
     * a caller that opens links from outside the app checks it first.
     */
    fun parse(path: String, fragment: String?): Parsed? {
        val token = PATH.matchEntire(path)?.let { LetterToken.parse(it.groupValues[1]) } ?: return null
        if (fragment == null || !fragment.startsWith("k=")) return null
        val key = LetterKey.parseFragment(fragment.substring(2)) ?: return null
        return Parsed(token, key)
    }

    /**
     * The readable part of the link (`generateSlug`). Lowercasing comes first: it can turn a
     * character into an ASCII one, such as the Kelvin sign into `k`.
     */
    internal fun slug(title: String): String {
        val kept = title.lowercase().filter { it in 'a'..'z' || it in '0'..'9' || it == '-' || isEcmaScriptWhitespace(it) }
        val out = StringBuilder()
        var inWhitespace = false
        for (char in ecmaScriptTrim(kept)) {
            val whitespace = isEcmaScriptWhitespace(char)
            if (!whitespace) out.append(char) else if (!inWhitespace) out.append('-')
            inWhitespace = whitespace
        }
        return out.take(SLUG_LENGTH).trimEnd('-').toString()
    }
}
