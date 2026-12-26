package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.notehtml.forEachMatch
import com.yidhan.core.notehtml.get
import com.yidhan.core.notehtml.replacingEach
import java.util.regex.Matcher

/**
 * The web's Markdown paste: text that looks like Markdown becomes HTML, which is then read as
 * pasted HTML (`handlePaste` in `RichTextEditor.tsx`, `src/utils/markdownToHtml.ts`,
 * `PasteMarkdown.swift`). Step by step in the web's order, because each step works on what the
 * last one wrote.
 *
 * What the editor cannot hold yet is not converted: a pasted `---` stays as text until K8-4 puts its
 * step back.
 *
 * The patterns spell out their classes. `\s`, `\d`, `\w`, `.`, `^` and `$` mean one thing to
 * JavaScript, another to the JVM and another to Android.
 */
internal object PasteMarkdown {
    private const val SPACE = PasteMarkRules.SPACE

    /** `^` with the `m` flag: the start of the text, or after a line end. */
    private const val START = "(?<![^\\n\\r\\u2028\\u2029])"

    /** `$` with the `m` flag. */
    private const val END = "(?![^\\n\\r\\u2028\\u2029])"

    /** `.` */
    private const val ANY = "[^\\n\\r\\u2028\\u2029]"

    private val BLOCK = Regex("$START[$SPACE]*(?:#{1,6}[$SPACE]|>|[-*+][$SPACE]|[0-9]+\\.[$SPACE]|```|---[$SPACE]*$END)")
    private val INLINE = Regex("\\*\\*[^*]+\\*\\*|~~[^~]+~~|`[^`]+`|\\[[^\\]]+\\]\\([^)]+\\)")

    fun looksLikeMarkdown(text: String): Boolean = BLOCK.containsMatchIn(text) || INLINE.containsMatchIn(text)

    private val RAW_BLOCK = Regex("[ \\t]*<(?:p|h[1-6]|ul|ol|pre|blockquote|hr)(?:[$SPACE]|>|/)", RegexOption.IGNORE_CASE)
    private val RAW_PRE = Regex("[ \\t]*<pre(?![A-Za-z0-9_])", RegexOption.IGNORE_CASE)
    private val PRE_END = Regex("</pre[$SPACE]*>", RegexOption.IGNORE_CASE)
    private val BLANK_LINE = Regex("\\n[ \\t]*\\n")

    /** [markdown] has `\n` line ends only. HTML blocks at its start are read as HTML, one by one. */
    fun toHtml(markdown: String): String = buildString {
        var at = skipBlankLines(markdown, 0)
        if (RAW_BLOCK.matchAt(markdown, at) == null) return body(markdown)
        while (at < markdown.length && RAW_BLOCK.matchAt(markdown, at) != null) {
            val end = if (RAW_PRE.matchAt(markdown, at) != null) PRE_END.find(markdown, at)?.range?.last?.plus(1) else BLANK_LINE.find(markdown, at)?.range?.first
            append(markdown, at, end ?: markdown.length)
            at = skipBlankLines(markdown, end ?: markdown.length)
        }
        if (at < markdown.length) append(body(markdown.substring(at)))
    }

    private fun skipBlankLines(text: String, from: Int): Int {
        var at = from
        while (true) {
            var end = at
            while (end < text.length && (text[end] == ' ' || text[end] == '\t')) end++
            if (end == text.length || text[end] != '\n') return at
            at = end + 1
        }
    }

    private val FENCE = Regex("```[A-Za-z0-9_]*\\n([\\s\\S]*?)```")
    private val CODE = Regex("`([^`]+)`")
    private val HEADING = Regex("$START(#{1,6}) ($ANY*)$END")
    private val BOLD_ITALIC = Regex("\\*\\*\\*([^*]+)\\*\\*\\*")
    private val BOLD = Regex("\\*\\*([^*]+)\\*\\*")
    private val ITALIC = Regex("\\*([^*]+)\\*")
    private val STRIKE = Regex("~~([^~]+)~~")
    private val LINK = Regex("\\[([^\\]]+)\\]\\(([^)]+)\\)")
    private val QUOTE = Regex("$START&gt; ($ANY*)$END")
    private val TASK = Regex("$START- \\[([ xX])\\] ($ANY*)$END\\n?")
    private val BULLET = Regex("$START- (?!\\[[ xX]\\])($ANY*)$END\\n?")
    private val NUMBER = Regex("$START[0-9]+\\. ($ANY*)$END\\n?")
    private val HELD = Regex("\\uE000FENCE([0-9]+)\\uE000")
    private val LINES_BETWEEN_BLOCKS = Regex("\\n+(?=</?(?:li|ul|ol|blockquote|pre|h[1-6]|p)(?![A-Za-z0-9_]))")
    private val BLOCK_STARTS = listOf("\uE000FENCE", "<h", "<ul", "<ol", "<li", "<blockquote", "<pre")

    private fun body(markdown: String): String {
        var html = markdown.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        // Code is held aside: every step below reads a line end as prose.
        val fenced = mutableListOf<String>()
        html = html.replacingEach(FENCE) {
            fenced += "<pre><code>${it[1].removeSuffix("\n")}</code></pre>"
            "\uE000FENCE${fenced.lastIndex}\uE000"
        }
        html = html.replacingEach(CODE) { "<code>${it[1]}</code>" }
        html = html.replacingEach(HEADING) { val tag = "h${it[1].length}"; "<$tag>${it[2]}</$tag>" }
        html = html.replacingEach(BOLD_ITALIC) { "<strong><em>${it[1]}</em></strong>" }
        html = html.replacingEach(BOLD) { "<strong>${it[1]}</strong>" }
        html = html.replacingEach(ITALIC) { "<em>${it[1]}</em>" }
        html = html.replacingEach(STRIKE) { "<s>${it[1]}</s>" }
        html = html.replacingEach(QUOTE) { "<blockquote>${it[1]}</blockquote>" }
        html = lists(html, TASK, "<ul data-type=\"taskList\">", "</ul>") { "<li data-type=\"taskItem\" data-checked=\"${it[1] != " "}\"><p>${it[2]}</p></li>" }
        html = lists(html, BULLET, "<ul>", "</ul>") { "<li>${it[1]}</li>" }
        html = lists(html, NUMBER, "<ol>", "</ol>") { "<li>${it[1]}</li>" }
        html = html.replacingEach(LINK) { "<a href=\"${it[2]}\">${it[1]}</a>" }
        html = html.split("\n\n").joinToString("") { part ->
            val block = NoteValidation.ecmaScriptTrim(part)
            if (block.isEmpty() || BLOCK_STARTS.any(block::startsWith)) block else "<p>$block</p>"
        }
        html = LINES_BETWEEN_BLOCKS.replace(html, "").replace("\n", "<br>")
        // The text can hold a placeholder of its own. It stays as it is.
        return html.replacingEach(HELD) { fenced.getOrNull(it[1].toIntOrNull() ?: -1) ?: it.group() }
    }

    /**
     * Lines that follow each other are the items of one list. Joined here, not by a repeated group
     * in the pattern: that one overflows the JVM's stack on a list of some thousand lines.
     */
    private fun lists(html: String, line: Regex, open: String, close: String, item: (Matcher) -> String): String = buildString {
        var end = 0
        var isOpen = false
        html.forEachMatch(line) { match ->
            if (isOpen && match.start() != end) {
                append("$close\n")
                isOpen = false
            }
            append(html, end, match.start())
            if (!isOpen) append(open)
            isOpen = true
            append(item(match))
            end = match.end()
        }
        if (isOpen) append("$close\n")
        append(html, end, html.length)
    }
}
