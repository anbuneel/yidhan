package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.notehtml.asciiLowercase
import com.yidhan.core.notehtml.isAsciiLetter

/**
 * The address the Link dialog stores for what the writer typed, as the web's popover decides it
 * (`parseLinkAddress` in `src/editor/linkAddress.ts`, `LinkAddress.swift`): the input is trimmed,
 * read as a URL by the WHATWG URL standard, and kept only when its scheme is `https`, `http`,
 * `mailto` or `tel`. The stored address is the one that was read, so `HTTPS://Example.com` is
 * stored as `https://example.com/`.
 *
 * This is the standard's parser for those four schemes, without a base URL. The tests replay the
 * web's answers (`linkAddresses` in `web-note-html.json`). `java.net.URL` follows another standard.
 * Three inputs the web accepts are refused, because a mistake would store an address the web never
 * would: a host with a letter outside ASCII, an IPv6 host in brackets, and a `mailto:` or `tel:`
 * whose path starts with `/`.
 */
object LinkAddress {
    /** The popover's words when it refuses an address. */
    const val REFUSAL = "Enter a full web address, email link, or phone link."

    private val SCHEME = Regex("([A-Za-z][A-Za-z0-9+.\\-]*):")

    /** The address to store, or null when the popover would refuse it. */
    fun parse(input: String): String? {
        val url = NoteValidation.ecmaScriptTrim(input).trim { it <= ' ' }.filterNot { it == '\t' || it == '\n' || it == '\r' }
        val scheme = SCHEME.matchAt(url, 0)?.groupValues?.get(1) ?: return null
        val rest = url.substring(scheme.length + 1)
        return when (val name = lowercase(scheme)) {
            "http", "https" -> web(name, rest)
            "mailto", "tel" -> opaque(name, rest)
            else -> null
        }
    }

    private fun lowercase(text: String) = String(CharArray(text.length) { text[it].asciiLowercase() })

    private fun web(scheme: String, input: String): String? {
        // Any run of slashes and backslashes before the host is skipped.
        val url = input.trimStart('/', '\\')
        val authority = url.takeWhile { it !in "/\\?#" }
        val at = authority.lastIndexOf('@')
        val user = if (at < 0) "" else authority.substring(0, at)
        val hostAndPort = authority.substring(at + 1)
        if ('[' in hostAndPort || ']' in hostAndPort) return null
        val host = host(hostAndPort.substringBefore(':')) ?: return null
        val digits = hostAndPort.substringAfter(':', "")
        if (!digits.all { it in '0'..'9' }) return null
        val port = if (digits.isEmpty()) null else digits.trimStart('0').ifEmpty { "0" }.takeIf { it.length <= 5 && it.toInt() <= 65535 } ?: return null

        return buildString {
            append(scheme).append("://")
            val name = encode(user.substringBefore(':'), USER)
            val password = encode(user.substringAfter(':', ""), USER)
            if (name.isNotEmpty() || password.isNotEmpty()) {
                append(name)
                if (password.isNotEmpty()) append(':').append(password)
                append('@')
            }
            append(host)
            if (port != null && port != (if (scheme == "http") "80" else "443")) append(':').append(port)
            val rest = url.substring(authority.length)
            val path = rest.takeWhile { it != '?' && it != '#' }
            append(path(path)).append(queryAndFragment(rest.substring(path.length), "$QUERY'"))
        }
    }

    /** Percent-decoded, checked and in lower case, or an IPv4 address when its last part is a number. */
    private fun host(raw: String): String? {
        val host = lowercase(percentDecoded(raw))
        // One outside ASCII needs IDNA, which this does not do.
        if (host.isEmpty() || host.any { it <= ' ' || it >= '\u007F' || it in "#%/:<>?@[\\]^|" }) return null
        val parts = host.split('.').let { if (it.last().isEmpty() && it.size > 1) it.dropLast(1) else it }
        val last = parts.last()
        val isNumber = last.isNotEmpty() && last.all { it in '0'..'9' } || last.startsWith("0x") && last.drop(2).all(::isHexDigit)
        return if (isNumber) ipv4(parts) else host
    }

    private fun ipv4(parts: List<String>): String? {
        if (parts.size > 4) return null
        val numbers = parts.map { ipv4Number(it) ?: return null }
        if (numbers.dropLast(1).any { it > 255 } || numbers.last() >= 1L shl (8 * (5 - numbers.size))) return null
        val address = numbers.dropLast(1).foldIndexed(numbers.last()) { i, sum, number -> sum + (number shl (8 * (3 - i))) }
        return (3 downTo 0).joinToString(".") { "${address shr (8 * it) and 255}" }
    }

    private fun ipv4Number(part: String): Long? = when {
        part.isEmpty() -> null
        part.startsWith("0x") -> number(part.drop(2), 16)
        part.length > 1 && part.startsWith("0") -> number(part.drop(1), 8)
        else -> number(part, 10)
    }

    private fun number(digits: String, radix: Int): Long? = when {
        digits.any { it.digitToIntOrNull(radix) == null || it > '\u007F' } -> null
        // Too big for any address. How much too big does not matter.
        digits.trimStart('0').length > 15 -> Long.MAX_VALUE
        else -> digits.ifEmpty { "0" }.toLong(radix)
    }

    /** `/` and `\` part the path. `.` and `..`, written with `%2e` too, are followed. */
    private fun path(raw: String): String {
        val parts = raw.drop(1).split('/', '\\')
        val out = mutableListOf<String>()
        parts.forEachIndexed { i, part ->
            val dots = lowercase(part).replace("%2e", ".")
            if (dots == "..") out.removeLastOrNull()
            if (dots != ".." && dots != ".") out += encode(part, PATH) else if (i == parts.lastIndex) out += ""
        }
        return "/" + out.joinToString("/")
    }

    private fun opaque(scheme: String, input: String): String? {
        if (input.startsWith("/")) return null
        val path = input.takeWhile { it != '?' && it != '#' }
        val rest = input.substring(path.length)
        // A space right before the query or the fragment is encoded, so it survives.
        val ending = if (rest.isNotEmpty() && path.endsWith(' ')) "%20" else ""
        return "$scheme:${encode(if (ending.isEmpty()) path else path.dropLast(1), "")}$ending${queryAndFragment(rest, QUERY)}"
    }

    private fun queryAndFragment(rest: String, querySet: String) = buildString {
        if (rest.startsWith("?")) append('?').append(encode(rest.substringBefore('#').drop(1), querySet))
        if ('#' in rest) append('#').append(encode(rest.substringAfter('#'), FRAGMENT))
    }

    // The standard's percent-encode sets, less the control characters and all outside ASCII, which each of them has.
    private const val FRAGMENT = " \"<>`"
    private const val QUERY = " \"#<>"
    private const val PATH = "$QUERY?^`{}"
    private const val USER = "$PATH/:;=@[\\]|"

    private fun encode(text: String, set: String): String = buildString {
        for (byte in text.toByteArray()) {
            val code = byte.toInt() and 0xFF
            if (code < 0x20 || code > 0x7E || code.toChar() in set) append('%').append(HEX[code shr 4]).append(HEX[code and 15])
            else append(code.toChar())
        }
    }

    private const val HEX = "0123456789ABCDEF"

    private fun isHexDigit(char: Char) = char in '0'..'9' || char in 'a'..'f' || char in 'A'..'F'

    private fun percentDecoded(text: String): String {
        val bytes = text.toByteArray()
        val out = java.io.ByteArrayOutputStream()
        var i = 0
        while (i < bytes.size) {
            val isEscape = bytes[i] == '%'.code.toByte() && i + 2 < bytes.size && isHexDigit(Char(bytes[i + 1].toInt() and 0xFF)) && isHexDigit(Char(bytes[i + 2].toInt() and 0xFF))
            out.write(if (isEscape) String(bytes, i + 1, 2, Charsets.US_ASCII).toInt(16) else bytes[i].toInt())
            i += if (isEscape) 3 else 1
        }
        return out.toString("UTF-8")
    }
}
