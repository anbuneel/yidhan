package com.yidhan.core.export

import com.yidhan.core.crypto.NoteValidation.ecmaScriptTrim
import com.yidhan.core.notehtml.HtmlSanitizer
import java.util.regex.Matcher

/**
 * The web's Markdown conversion, replacement by replacement (`WebMarkdown.swift`):
 * `htmlToMarkdown` in `src/utils/exportImport.ts`, and `markdownToHtml` in
 * `src/utils/markdownToHtml.ts`, which it needs to check its own work.
 *
 * It ports the regular expressions, and does not write Markdown from a parsed note, because the
 * file must have the web's bytes, quirks included. `web-markdown-export.json` holds the web's
 * output for every stored form in the corpus.
 */
internal object WebMarkdown {
    /** The note as Markdown, or as its own HTML when the web's importer would not give the note back from Markdown. */
    fun htmlToMarkdown(html: String): String {
        val original = HtmlSanitizer.sanitize(html)
        var md = html
        fun replace(pattern: Regex, with: (Matcher) -> String) {
            md = md.replacingEach(pattern, with)
        }

        replace(Html.h1) { "# ${it[1]}\n\n" }
        replace(Html.h2) { "## ${it[1]}\n\n" }
        replace(Html.h3) { "### ${it[1]}\n\n" }
        replace(Html.h456) { "#".repeat(it[1].toInt()) + " ${it[2]}\n\n" }
        for (bold in Html.bold) replace(bold) { "**${it[1]}**" }
        for (italic in Html.italic) replace(italic) { "*${it[1]}*" }
        replace(Html.underline) { "<u>${it[1]}</u>" }
        for (strike in Html.strike) replace(strike) { "~~${it[1]}~~" }
        for (fence in Html.fences) replace(fence) { "```\n${it[1]}\n```\n\n" }
        replace(Html.code) { "`${it[1]}`" }

        replace(Html.taskList) { list ->
            list(Html.taskItem, list[1]) { _, item ->
                val text = ecmaScriptTrim(Html.anyTag.replace(itemText(item), ""))
                "- [${if (Html.checked.containsMatchIn(item)) "x" else " "}] $text"
            }
        }
        replace(Html.orderedList) { list -> list(Html.item, list[1]) { index, item -> "${index + 1}. ${itemText(item)}" } }
        replace(Html.bulletList) { list -> list(Html.item, list[1]) { _, item -> "- ${itemText(item)}" } }
        replace(Html.blockquote) { quote -> quote[1].split("\n").joinToString("\n") { "> $it" } + "\n\n" }

        replace(Html.link) { "[${it[2]}](${it[1]})" }
        replace(Html.paragraph) { "${it[1]}\n\n" }
        replace(Html.lineBreak) { "\n" }
        replace(Html.rule) { "\n---\n\n" }
        replace(Html.anyTag) { "" }

        // In the web's order.
        md = md.replace("&nbsp;", " ").replace("&amp;", "&").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"")
        md = ecmaScriptTrim(md.replace(Html.newlineRun, "\n\n"))

        val comesBack = !Html.opensWithBlock.containsMatchIn(original) || HtmlSanitizer.sanitize(markdownToHtml(md)) == original
        return if (comesBack) md else withoutBlankLines(original)
    }

    private inline fun list(item: Regex, html: String, line: (Int, String) -> String): String {
        val items = mutableListOf<String>()
        val matcher = item.toPattern().matcher(html)
        while (matcher.find()) items += line(items.size, matcher.group())
        return items.joinToString("\n") + "\n\n"
    }

    private fun itemText(item: String) = ecmaScriptTrim(item.replacingEach(Html.item) { it[1] })

    private operator fun Matcher.get(group: Int): String = group(group).orEmpty()

    /**
     * One matcher for the whole text. Kotlin's own `replace` and `findAll` make one for each match,
     * and on Android each copies the text: a list of 20,000 items took gigabytes of copying.
     */
    private inline fun String.replacingEach(pattern: Regex, with: (Matcher) -> String): String {
        val matcher = pattern.toPattern().matcher(this)
        if (!matcher.find()) return this
        val text = this
        return buildString(length) {
            var done = 0
            do {
                append(text, done, matcher.start()).append(with(matcher))
                done = matcher.end()
            } while (matcher.find())
            append(text, done, text.length)
        }
    }

    /**
     * A blank line ends a block of HTML in Markdown, so one inside a kept code block would cut it
     * short on import (issue #390). `&#10;` reads back as the same newline.
     */
    private fun withoutBlankLines(html: String) = html.replace(Html.newlineBeforeBlankLine, "&#10;")

    fun markdownToHtml(md: String): String {
        fun skipBlankLines(from: Int) = Markdown.blankLines.matchAt(md, from)?.let { it.range.last + 1 } ?: from
        fun rawBlockEnd(from: Int): Int = if (Markdown.opensCode.matchesAt(md, from)) {
            Markdown.closesCode.find(md, from)?.let { it.range.last + 1 }
        } else {
            Markdown.blankLine.find(md, from)?.range?.first
        } ?: md.length

        var at = skipBlankLines(0)
        if (!Markdown.rawBlock.matchesAt(md, at)) return bodyToHtml(md)
        return buildString {
            while (at < md.length && Markdown.rawBlock.matchesAt(md, at)) {
                val end = rawBlockEnd(at)
                append(HtmlSanitizer.sanitize(ecmaScriptTrim(md.substring(at, end))))
                at = skipBlankLines(end)
            }
            if (at < md.length) append(bodyToHtml(md.substring(at)))
        }
    }

    private fun bodyToHtml(md: String): String {
        var html = md.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        fun replace(pattern: Regex, with: (Matcher) -> String) {
            html = html.replacingEach(pattern, with)
        }

        replace(Markdown.fence) { "<pre><code>${it[2].removeSuffix("\n")}</code></pre>" }
        // Fenced blocks wait outside while the rest changes.
        val fenced = mutableListOf<String>()
        replace(Markdown.codeBlock) { "\uE000FENCE${fenced.size}\uE000".also { _ -> fenced += it[0] } }
        replace(Markdown.inlineCode) { "<code>${it[1]}</code>" }

        replace(Markdown.h456) { "<h${it[1].length}>${it[2]}</h${it[1].length}>" }
        replace(Markdown.h3) { "<h3>${it[1]}</h3>" }
        replace(Markdown.h2) { "<h2>${it[1]}</h2>" }
        replace(Markdown.h1) { "<h1>${it[1]}</h1>" }
        replace(Markdown.boldItalic) { "<strong><em>${it[1]}</em></strong>" }
        replace(Markdown.bold) { "<strong>${it[1]}</strong>" }
        replace(Markdown.italic) { "<em>${it[1]}</em>" }
        replace(Markdown.strike) { "<s>${it[1]}</s>" }
        replace(Markdown.rule) { "<hr>" }
        replace(Markdown.quote) { "<blockquote>${it[1]}</blockquote>" }

        replace(Markdown.task) { "<li data-type=\"taskItem\" data-checked=\"${it[1] != " "}\"><p>${it[2]}</p></li>" }
        html = wrapRuns(html, Markdown.taskLine, "<ul data-type=\"taskList\">", "</ul>\n")
        replace(Markdown.bullet) { "<li>${it[1]}</li>" }
        html = wrapRuns(html, Markdown.bulletLine, "<ul>", "</ul>\n")
        replace(Markdown.numbered) { "<li data-ordered>${it[1]}</li>" }
        html = wrapRuns(html, Markdown.numberedLine, "<ol>", "</ol>\n").replace(" data-ordered", "")
        replace(Markdown.link) { "<a href=\"${it[2]}\">${it[1]}</a>" }

        html = html.split("\n\n").joinToString("") { part ->
            val text = ecmaScriptTrim(part)
            if (text.isEmpty() || Markdown.blockStarts.any(text::startsWith)) text else "<p>$text</p>"
        }
        html = html.replace(Markdown.newlinesBeforeBlock, "").replace("\n", "<br>")
        replace(Markdown.placeholder) { it[1].toIntOrNull()?.let(fenced::getOrNull) ?: "undefined" }
        return html
    }

    /**
     * `html.replace(/(?:line)+/g, run => open + run.replace(/\n+$/, '') + close)`. In a loop,
     * because the JVM's `(?:…)+` calls itself for each line and overflows on a long list.
     */
    private fun wrapRuns(html: String, line: Regex, open: String, close: String): String {
        val matcher = line.toPattern().matcher(html)
        var found = matcher.find()
        return buildString(html.length) {
            var done = 0
            while (found) {
                val start = matcher.start()
                append(html, done, start)
                done = start
                while (found && matcher.start() == done) {
                    done = matcher.end()
                    found = matcher.find()
                }
                append(open).append(html.substring(start, done).trimEnd('\n')).append(close)
            }
            append(html, done, html.length)
        }
    }

    // The patterns, each named for what the web's own matches.
    //
    // A regular expression means one thing in JavaScript, another on Android and a third on the JVM
    // the tests run on. These are written so that all three agree: no `.`, `\s`, `\d`, `\w`, `\b`,
    // no flags, and no `^` or `$` for a line. The pieces below stand for JavaScript's.

    /** `.` */
    private const val DOT = "[^\\n\\r\\u2028\\u2029]"

    /** `.` under the `s` flag. */
    private const val ANY = "[\\s\\S]"

    /** `\s` */
    private const val SPACE = "[\\t\\n\\u000B\\f\\r \\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000\\uFEFF]"

    /** `^` and `$` under the `m` flag. */
    private const val START = "(?:^|(?<=[\\n\\r\\u2028\\u2029]))"
    private const val END = "(?=[\\n\\r\\u2028\\u2029]|\\z)"

    /** `\b` after a word. */
    private const val WORD_END = "(?![A-Za-z0-9_])"

    /** [word] under the `i` flag: `[pP][rR][eE]`. */
    private fun ci(word: String) = word.map { if (it in 'a'..'z' || it in 'A'..'Z') "[${it.lowercaseChar()}${it.uppercaseChar()}]" else "$it" }.joinToString("")

    private fun element(tag: String, content: String = DOT) = Regex("<${ci(tag)}[^>]*>($content*?)</${ci(tag)}>")

    private val block = "(?:${ci("p")}|${ci("h")}[1-6]|${ci("ul")}|${ci("ol")}|${ci("pre")}|${ci("blockquote")}|${ci("hr")})"

    /** What `htmlToMarkdown` looks for. */
    private object Html {
        val h1 = element("h1")
        val h2 = element("h2")
        val h3 = element("h3")
        val h456 = Regex("<${ci("h")}([4-6])[^>]*>($DOT*?)</${ci("h")}\\1>")
        val bold = listOf(element("strong"), element("b"))
        val italic = listOf(element("em"), element("i"))
        val underline = element("u")
        val strike = listOf(element("s"), element("strike"))
        val fences = listOf(
            Regex("<${ci("pre")}[^>]*><${ci("code")}[^>]*>($ANY*?)</${ci("code")}></${ci("pre")}>"),
            element("pre", ANY),
        )
        val code = element("code")
        val taskList = Regex("<${ci("ul")}[^>]*${ci("data-type=\"taskList\"")}[^>]*>($ANY*?)</${ci("ul")}>")
        val taskItem = Regex("<${ci("li")}[^>]*${ci("data-type=\"taskItem\"")}[^>]*>($ANY*?)</${ci("li")}>")
        val checked = Regex(ci("data-checked=\"true\""))
        val item = element("li", ANY)
        val orderedList = element("ol", ANY)
        val bulletList = element("ul", ANY)
        val blockquote = element("blockquote", ANY)
        val link = Regex("<${ci("a")}[^>]*${ci("href")}=\"([^\"]*)\"[^>]*>($DOT*?)</${ci("a")}>")
        val paragraph = element("p", ANY)
        val lineBreak = Regex("<${ci("br")}$SPACE*/?>")
        val rule = Regex("<${ci("hr")}$SPACE*/?>")
        val anyTag = Regex("<[^>]+>")
        val newlineRun = Regex("\\n{3,}")
        val newlineBeforeBlankLine = Regex("\\n(?=[ \\t]*\\r?\\n)")
        val opensWithBlock = Regex("^<$block(?:$SPACE|>)")
    }

    /** What `markdownToHtml` looks for. */
    private object Markdown {
        val rawBlock = Regex("[ \\t]*<$block(?:$SPACE|>|/)")
        val blankLines = Regex("(?:[ \\t]*\\r?\\n)+")
        val blankLine = Regex("\\r?\\n[ \\t]*\\r?\\n")
        val opensCode = Regex("[ \\t]*<${ci("pre")}$WORD_END")
        val closesCode = Regex("</${ci("pre")}$SPACE*>")

        val fence = Regex("```([A-Za-z0-9_]*)\\n($ANY*?)```")
        val codeBlock = Regex("<${ci("pre")}$ANY*?</${ci("pre")}>")
        val inlineCode = Regex("`([^`]+)`")
        val h456 = Regex("$START(#{4,6}) ($DOT*)$END")
        val h3 = Regex("$START### ($DOT*)$END")
        val h2 = Regex("$START## ($DOT*)$END")
        val h1 = Regex("$START# ($DOT*)$END")
        val boldItalic = Regex("\\*\\*\\*([^*]+)\\*\\*\\*")
        val bold = Regex("\\*\\*([^*]+)\\*\\*")
        val italic = Regex("\\*([^*]+)\\*")
        val strike = Regex("~~([^~]+)~~")
        val rule = Regex("$START---$END")
        val quote = Regex("$START&${ci("gt")}; ($DOT*)$END")
        val task = Regex("$START- \\[([ xX])\\] ($DOT*)$END")
        val taskLine = Regex("<li data-type=\"taskItem\"[^>]*>$DOT*?</li>\\n?")
        val bullet = Regex("$START- (?!\\[[ xX]\\])($DOT*)$END")
        val bulletLine = Regex("<li>(?!<p>)$DOT*</li>\\n?")
        val numbered = Regex("$START[0-9]+\\. ($DOT*)$END")
        val numberedLine = Regex("<li data-ordered>$DOT*?</li>\\n?")
        val link = Regex("\\[([^\\]]+)\\]\\(([^)]+)\\)")
        val newlinesBeforeBlock = Regex("\\n+(?=</?(?:li|ul|ol|blockquote|pre|h[1-6]|hr|p)$WORD_END)")
        val placeholder = Regex("\\uE000FENCE([0-9]+)\\uE000")
        val blockStarts = listOf("\uE000FENCE", "<h", "<ul", "<ol", "<li", "<blockquote", "<pre", "<hr")
    }
}
