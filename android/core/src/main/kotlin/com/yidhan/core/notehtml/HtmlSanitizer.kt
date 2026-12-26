package com.yidhan.core.notehtml

import com.yidhan.core.crypto.NoteValidation.ecmaScriptTrim
import com.yidhan.core.crypto.NoteValidation.isEcmaScriptWhitespace
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode

/**
 * `sanitizeHtml` in `src/utils/sanitize.ts`: DOMPurify with the web's allowlist and hook, over
 * jsoup's parse of the same HTML (`ImportSanitizer.swift`). `web-backup-restore.json` and
 * `web-note-html.json` hold the web's output, and this gives the same text.
 *
 * - An element not on the list goes and its content stays, except the ones DOMPurify drops
 *   whole, such as `script` and `svg`. Comments go.
 * - An attribute stays when DOMPurify keeps it: on the list or any `data-*` or `aria-*`, with a
 *   value that cannot break out of the markup and is not a `javascript:` address.
 * - The hook: `class` goes, `style` stays only as `text-align` on a block, a link that opens a
 *   new tab gets `rel`, and an `input` stays only as a checkbox nobody can press.
 *
 * Badly broken HTML can nest differently than in a browser. What comes out is still only listed
 * elements and escaped text.
 */
internal object HtmlSanitizer {
    /** `ALLOWED_TAGS`. */
    private val allowedTags = setOf(
        "p", "br", "strong", "em", "u", "s", "code", "pre", "mark", "h1", "h2", "h3", "h4", "h5", "h6",
        "ul", "ol", "li", "label", "input", "blockquote", "hr", "a", "span", "div",
    )
    private val voidTags = setOf("br", "hr", "input")
    private val alignedTags = setOf("p", "h1", "h2", "h3", "blockquote")

    // No `i` flag and no `\w`: Android and the JVM read both differently. Values are lowercased first.
    private val customAttribute = Regex("""data-[-A-Za-z0-9_.\x{B7}-\x{10FFFF}]+|aria-[-A-Za-z0-9_]+""")
    private val breakout = Regex("""(?:--!?|\])>|</(?:style|script|title|xmp|textarea|noscript|iframe|noembed|noframes)""")
    private val allowedUri = Regex("""(?:(?:f|ht)tps?|mailto|tel|callto|sms|cid|xmpp|matrix):|[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|\z)""")

    fun sanitize(html: String): String {
        // DOMPurify returns text with no markup as it is.
        if ('<' !in html) return html
        // As DOMPurify: parsed as a whole page, which loses the white space at the start, so that is put back.
        val page = Jsoup.parse(html.replace("\r\n", "\n").replace('\r', '\n'))
        return buildString(html.length) {
            append(html.takeWhile { it in "\r\n\t " })
            // A `noscript` is dropped whole, but a browser moves what is in one at the very start into the body.
            for (early in page.head().select("noscript")) writeAll(early.childNodes())
            writeAll(page.body().childNodes())
        }
    }

    private fun StringBuilder.writeAll(nodes: List<Node>) {
        for (node in nodes) when (node) {
            is TextNode -> appendHtmlText(node.wholeText)
            is Element -> write(node)
        }
    }

    private fun StringBuilder.write(element: Element) {
        val tag = element.normalName()
        if (tag in NoteHtmlParser.droppedWithContent) return
        if (tag !in allowedTags) return writeAll(element.childNodes())
        val attributes = attributes(element, tag) ?: return
        append('<').append(tag)
        for ((name, value) in attributes) {
            append(' ').append(name).append("=\"")
            append(value.replace("&", "&amp;").replace("\"", "&quot;").replace("\u00A0", "&nbsp;")).append('"')
        }
        append('>')
        if (tag in voidTags) return
        writeAll(element.childNodes())
        append("</").append(tag).append('>')
    }

    /** What is left of the attributes, in order. Null when the hook removes the element. */
    private fun attributes(element: Element, tag: String): Map<String, String>? {
        val kept = linkedMapOf<String, String>()
        for (attribute in element.attributes()) {
            val name = attribute.key.lowercase()
            val value = ecmaScriptTrim(attribute.value)
            if (isAllowed(name, value)) kept[name] = value
        }
        kept["style"]?.takeIf { it.isNotEmpty() }?.let { style ->
            val align = textAlign(style)
            if (align != null && tag in alignedTags) kept["style"] = "text-align: $align;" else kept -= "style"
        }
        if (tag == "a" && kept["target"] == "_blank") kept["rel"] = "noopener noreferrer"
        if (tag == "input") {
            if (kept["type"]?.asciiLowercase() != "checkbox") return null
            kept["type"] = "checkbox"
            kept["disabled"] = ""
            if ("checked" in kept) kept["checked"] = ""
        }
        return kept
    }

    /** `_isValidAttribute`. */
    private fun isAllowed(name: String, value: String): Boolean = when {
        breakout.containsMatchIn(value.asciiLowercase()) -> false
        customAttribute.matches(name) -> true
        name !in NoteHtmlParser.allowedAttributes -> false
        name == "style" || value.isEmpty() -> true
        else -> allowedUri.matchesAt(value.filterNot(::isAttributeSpace).asciiLowercase(), 0)
    }

    /** `ATTR_WHITESPACE`: taken out before the address is looked at. */
    private fun isAttributeSpace(char: Char) = char <= ' ' || char in '\u2000'..'\u2029' || char in "\u00A0\u1680\u180E\u205F\u3000"

    /** The hook's `/^text-align\s*:\s*(left|right|center|justify)\s*;?$/i` on the trimmed style. */
    private fun textAlign(style: String): String? {
        val parts = style.asciiLowercase().removeSuffix(";").split(':')
        if (parts.size != 2 || parts[0].trimEnd(::isEcmaScriptWhitespace) != "text-align") return null
        return ecmaScriptTrim(parts[1]).takeIf { it in setOf("left", "right", "center", "justify") }
    }

    /** Case as JavaScript's `i` flag ignores it for these patterns: ASCII letters only. */
    private fun String.asciiLowercase() = String(CharArray(length) { if (this[it] in 'A'..'Z') this[it] + 32 else this[it] })
}
