import Foundation

/// The web's Markdown conversion, ported line for line (173-2):
///
/// - `htmlToMarkdown` (`src/utils/exportImport.ts`): a fixed list of regular expression
///   replacements over the stored HTML, then a round trip. If the web's own importer
///   (`markdownToHtml`, then `sanitizeHtml`) would not give back the sanitized note, the
///   note is written as its sanitized HTML instead, which Markdown allows.
/// - `markdownToHtml` (`src/utils/markdownToHtml.ts`): needed here for that round trip.
///
/// Why a port of the regular expressions and not a serializer over `NoteDocument`: the
/// web's output is whatever those replacements give, quirks included (`<ul>` is caught
/// by the underline rule, text is never escaped, only five entities are decoded), and
/// the round trip decides between Markdown and HTML by comparing strings. A serializer
/// over the parsed note would write different bytes for most notes. The phone writes the
/// web's bytes, so a file is the same whichever device made it, and
/// `web-markdown-export.json` holds the web's output for every stored form in the
/// corpus.
///
/// `WebRegex` explains how each pattern keeps JavaScript's meaning on ICU.
enum WebMarkdown {
    typealias P = WebRegex.Pattern

    // MARK: htmlToMarkdown

    /// `htmlToMarkdown`. Throws only if the sanitizer cannot parse at all.
    static func htmlToMarkdown(_ html: String) throws -> String {
        let original = try ImportSanitizer.sanitize(html)
        var md = html

        // Headers
        md = R.h1.replaceAll(in: md) { "# \($0[1])\n\n" }
        md = R.h2.replaceAll(in: md) { "## \($0[1])\n\n" }
        md = R.h3.replaceAll(in: md) { "### \($0[1])\n\n" }
        md = R.h456.replaceAll(in: md) { String(repeating: "#", count: Int($0[1]) ?? 0) + " " + $0[2] + "\n\n" }

        // Bold and italic
        md = R.strong.replaceAll(in: md) { "**\($0[1])**" }
        md = R.b.replaceAll(in: md) { "**\($0[1])**" }
        md = R.em.replaceAll(in: md) { "*\($0[1])*" }
        md = R.i.replaceAll(in: md) { "*\($0[1])*" }

        // Underline (no markdown equivalent, use HTML)
        md = R.u.replaceAll(in: md) { "<u>\($0[1])</u>" }

        // Strikethrough
        md = R.s.replaceAll(in: md) { "~~\($0[1])~~" }
        md = R.strike.replaceAll(in: md) { "~~\($0[1])~~" }

        // Code: fenced blocks first.
        md = R.preCode.replaceAll(in: md) { "```\n\($0[1])\n```\n\n" }
        md = R.pre.replaceAll(in: md) { "```\n\($0[1])\n```\n\n" }
        md = R.code.replaceAll(in: md) { "`\($0[1])`" }

        // Task lists
        md = R.taskList.replaceAll(in: md) { groups in
            let items = R.taskItem.matches(in: groups[1])
            return items.map { item in
                let isChecked = R.checked.test(item)
                let text = JSString.trim(R.liOnce.replaceFirst(in: item) { $0[1] })
                let cleanText = JSString.trim(R.anyTag.replaceAll(in: text) { _ in "" })
                return "- [\(isChecked ? "x" : " ")] \(cleanText)"
            }.joined(separator: "\n") + "\n\n"
        }

        // Ordered lists
        md = R.ol.replaceAll(in: md) { groups in
            let items = R.li.matches(in: groups[1])
            return items.enumerated().map { index, item in
                let text = JSString.trim(R.liOnce.replaceFirst(in: item) { $0[1] })
                return "\(index + 1). \(text)"
            }.joined(separator: "\n") + "\n\n"
        }

        // Unordered lists
        md = R.ul.replaceAll(in: md) { groups in
            let items = R.li.matches(in: groups[1])
            return items.map { item in
                "- " + JSString.trim(R.liOnce.replaceFirst(in: item) { $0[1] })
            }.joined(separator: "\n") + "\n\n"
        }

        // Blockquote
        md = R.blockquote.replaceAll(in: md) { groups in
            JSString.split(groups[1], "\n").map { "> \($0)" }.joined(separator: "\n") + "\n\n"
        }

        // Links
        md = R.link.replaceAll(in: md) { "[\($0[2])](\($0[1]))" }

        // Paragraphs and line breaks
        md = R.p.replaceAll(in: md) { "\($0[1])\n\n" }
        md = R.br.replaceAll(in: md) { _ in "\n" }
        md = R.hr.replaceAll(in: md) { _ in "\n---\n\n" }

        // Remove remaining HTML tags
        md = R.anyTag.replaceAll(in: md) { _ in "" }

        // Decode HTML entities, in the web's order.
        md = JSString.replaceAll(md, "&nbsp;", with: " ")
        md = JSString.replaceAll(md, "&amp;", with: "&")
        md = JSString.replaceAll(md, "&lt;", with: "<")
        md = JSString.replaceAll(md, "&gt;", with: ">")
        md = JSString.replaceAll(md, "&quot;", with: "\"")

        // Clean up extra whitespace
        md = R.newlineRun.replaceAll(in: md) { _ in "\n\n" }
        md = JSString.trim(md)

        if R.blockStart.test(original), try ImportSanitizer.sanitize(markdownToHtml(md)) != original {
            return withoutBlankLines(original)
        }
        return md
    }

    /// `withoutBlankLines` (issue #390). A blank line ends a Markdown HTML block, so a
    /// blank line inside a kept body's code block would end it early on import. Writes
    /// the newline before each blank line as `&#10;`, which HTML parsing reads back as
    /// the same text.
    static func withoutBlankLines(_ html: String) -> String {
        R.newlineBeforeBlankLine.replaceAll(in: html) { _ in "&#10;" }
    }

    // MARK: markdownToHtml

    /// `markdownToHtml`. Throws only if the sanitizer cannot parse at all.
    static func markdownToHtml(_ md: String) throws -> String {
        let ns = md as NSString
        var pos = skipBlankLines(ns, 0)
        guard startsRawBlock(ns, pos) else { return convertMarkdownBody(md) }

        var parts: [String] = []
        while pos < ns.length, startsRawBlock(ns, pos) {
            let end = rawBlockEnd(ns, pos)
            parts.append(try ImportSanitizer.sanitize(JSString.trim(ns.substring(with: NSRange(location: pos, length: end - pos)))))
            pos = skipBlankLines(ns, end)
        }
        if pos < ns.length { parts.append(convertMarkdownBody(ns.substring(from: pos))) }
        return parts.joined()
    }

    private static func startsRawBlock(_ md: NSString, _ pos: Int) -> Bool {
        R.rawBlockAt.matchEnd(in: md, at: pos) != nil
    }

    private static func skipBlankLines(_ md: NSString, _ pos: Int) -> Int {
        R.blankLineRunAt.matchEnd(in: md, at: pos) ?? pos
    }

    private static func rawBlockEnd(_ md: NSString, _ pos: Int) -> Int {
        if R.preOpenAt.matchEnd(in: md, at: pos) != nil {
            guard let closing = R.preCloseFrom.firstMatch(in: md, from: pos) else { return md.length }
            return closing.location + closing.length
        }
        guard let blankLine = R.blankLineFrom.firstMatch(in: md, from: pos) else { return md.length }
        return blankLine.location
    }

    private static func convertMarkdownBody(_ md: String) -> String {
        var html = md

        // Escape HTML
        html = JSString.replaceAll(html, "&", with: "&amp;")
        html = JSString.replaceAll(html, "<", with: "&lt;")
        html = JSString.replaceAll(html, ">", with: "&gt;")

        // Code blocks
        html = R.fence.replaceAll(in: html) { groups in
            var code = groups[2]
            if code.utf16.last == 0x0A { code = String(decoding: code.utf16.dropLast(), as: UTF16.self) }
            return "<pre><code>\(code)</code></pre>"
        }

        // Hold fenced blocks aside.
        var fenced: [String] = []
        html = R.preBlock.replaceAll(in: html) { groups in
            fenced.append(groups[0])
            return "\u{E000}FENCE\(fenced.count - 1)\u{E000}"
        }

        // Inline code
        html = R.inlineCode.replaceAll(in: html) { "<code>\($0[1])</code>" }

        // Headers
        html = R.mdHeading456.replaceAll(in: html) { groups in
            let level = groups[1].utf16.count
            return "<h\(level)>\(groups[2])</h\(level)>"
        }
        html = R.mdH3.replaceAll(in: html) { "<h3>\($0[1])</h3>" }
        html = R.mdH2.replaceAll(in: html) { "<h2>\($0[1])</h2>" }
        html = R.mdH1.replaceAll(in: html) { "<h1>\($0[1])</h1>" }

        // Bold and italic
        html = R.mdBoldItalic.replaceAll(in: html) { "<strong><em>\($0[1])</em></strong>" }
        html = R.mdBold.replaceAll(in: html) { "<strong>\($0[1])</strong>" }
        html = R.mdItalic.replaceAll(in: html) { "<em>\($0[1])</em>" }

        // Strikethrough
        html = R.mdStrike.replaceAll(in: html) { "<s>\($0[1])</s>" }

        // Horizontal rule
        html = R.mdRule.replaceAll(in: html) { _ in "<hr>" }

        // Blockquotes
        html = R.mdQuote.replaceAll(in: html) { "<blockquote>\($0[1])</blockquote>" }

        // Task lists
        html = R.mdTask.replaceAll(in: html) { groups in
            let isChecked = groups[1].lowercased() == "x"
            return "<li data-type=\"taskItem\" data-checked=\"\(isChecked)\"><p>\(groups[2])</p></li>"
        }
        html = R.mdTaskRun.replaceAll(in: html) { "<ul data-type=\"taskList\">\(trimTrailingNewlines($0[0]))</ul>\n" }

        // Unordered lists
        html = R.mdBullet.replaceAll(in: html) { "<li>\($0[1])</li>" }
        html = R.mdBulletRun.replaceAll(in: html) { "<ul>\(trimTrailingNewlines($0[0]))</ul>\n" }

        // Ordered lists
        html = R.mdNumbered.replaceAll(in: html) { "<li data-ordered>\($0[1])</li>" }
        html = R.mdNumberedRun.replaceAll(in: html) { "<ol>\(trimTrailingNewlines($0[0]))</ol>\n" }
        html = JSString.replaceAll(html, " data-ordered", with: "")

        // Links
        html = R.mdLink.replaceAll(in: html) { "<a href=\"\($0[2])\">\($0[1])</a>" }

        // Paragraphs
        let blockStarts = ["\u{E000}FENCE", "<h", "<ul", "<ol", "<li", "<blockquote", "<pre", "<hr"]
        html = JSString.split(html, "\n\n").map { line in
            let trimmed = JSString.trim(line)
            if trimmed.isEmpty { return "" }
            if blockStarts.contains(where: { JSString.startsWith(trimmed, $0) }) { return trimmed }
            return "<p>\(trimmed)</p>"
        }.joined()

        // Line breaks within paragraphs.
        html = R.structuralNewlines.replaceAll(in: html) { _ in "" }
        html = JSString.replaceAll(html, "\n", with: "<br>")

        return R.fencePlaceholder.replaceAll(in: html) { groups in
            guard let index = Int(groups[1]), fenced.indices.contains(index) else { return "undefined" }
            return fenced[index]
        }
    }

    /// `.replace(/\n+$/, '')`.
    private static func trimTrailingNewlines(_ string: String) -> String {
        var units = Array(string.utf16)
        while units.last == 0x0A { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }

    // MARK: Patterns

    /// Each pattern, with the web's source beside it.
    enum R {
        private static let dot = P.dot
        private static let space = P.space
        private static func ci(_ word: String) -> String { P.ci(word) }

        // htmlToMarkdown
        /// `/<h1[^>]*>(.*?)<\/h1>/gi`
        static let h1 = WebRegex("<\(ci("h1"))[^>]*>(\(dot)*?)</\(ci("h1"))>")
        static let h2 = WebRegex("<\(ci("h2"))[^>]*>(\(dot)*?)</\(ci("h2"))>")
        static let h3 = WebRegex("<\(ci("h3"))[^>]*>(\(dot)*?)</\(ci("h3"))>")
        /// `/<h([4-6])[^>]*>(.*?)<\/h\1>/gi`
        static let h456 = WebRegex("<\(ci("h"))([4-6])[^>]*>(\(dot)*?)</\(ci("h"))\\1>")
        /// `/<strong[^>]*>(.*?)<\/strong>/gi`
        static let strong = WebRegex("<\(ci("strong"))[^>]*>(\(dot)*?)</\(ci("strong"))>")
        static let b = WebRegex("<\(ci("b"))[^>]*>(\(dot)*?)</\(ci("b"))>")
        static let em = WebRegex("<\(ci("em"))[^>]*>(\(dot)*?)</\(ci("em"))>")
        static let i = WebRegex("<\(ci("i"))[^>]*>(\(dot)*?)</\(ci("i"))>")
        static let u = WebRegex("<\(ci("u"))[^>]*>(\(dot)*?)</\(ci("u"))>")
        static let s = WebRegex("<\(ci("s"))[^>]*>(\(dot)*?)</\(ci("s"))>")
        static let strike = WebRegex("<\(ci("strike"))[^>]*>(\(dot)*?)</\(ci("strike"))>")
        /// `/<pre[^>]*><code[^>]*>(.*?)<\/code><\/pre>/gis`
        static let preCode = WebRegex("<\(ci("pre"))[^>]*><\(ci("code"))[^>]*>([\\s\\S]*?)</\(ci("code"))></\(ci("pre"))>")
        /// `/<pre[^>]*>(.*?)<\/pre>/gis`
        static let pre = WebRegex("<\(ci("pre"))[^>]*>([\\s\\S]*?)</\(ci("pre"))>")
        /// `/<code[^>]*>(.*?)<\/code>/gi`
        static let code = WebRegex("<\(ci("code"))[^>]*>(\(dot)*?)</\(ci("code"))>")
        /// `/<ul[^>]*data-type="taskList"[^>]*>([\s\S]*?)<\/ul>/gi`
        static let taskList = WebRegex("<\(ci("ul"))[^>]*\(ci("data-type=\"taskList\""))[^>]*>([\\s\\S]*?)</\(ci("ul"))>")
        /// `/<li[^>]*data-type="taskItem"[^>]*>([\s\S]*?)<\/li>/gi`
        static let taskItem = WebRegex("<\(ci("li"))[^>]*\(ci("data-type=\"taskItem\""))[^>]*>([\\s\\S]*?)</\(ci("li"))>")
        /// `/data-checked="true"/i`
        static let checked = WebRegex(ci("data-checked=\"true\""))
        /// `/<li[^>]*>([\s\S]*?)<\/li>/gi`, and without `g` for one item.
        static let li = WebRegex("<\(ci("li"))[^>]*>([\\s\\S]*?)</\(ci("li"))>")
        static let liOnce = li
        /// `/<ol[^>]*>([\s\S]*?)<\/ol>/gi`
        static let ol = WebRegex("<\(ci("ol"))[^>]*>([\\s\\S]*?)</\(ci("ol"))>")
        /// `/<ul[^>]*>([\s\S]*?)<\/ul>/gi`
        static let ul = WebRegex("<\(ci("ul"))[^>]*>([\\s\\S]*?)</\(ci("ul"))>")
        /// `/<blockquote[^>]*>(.*?)<\/blockquote>/gis`
        static let blockquote = WebRegex("<\(ci("blockquote"))[^>]*>([\\s\\S]*?)</\(ci("blockquote"))>")
        /// `/<a[^>]*href="([^"]*)"[^>]*>(.*?)<\/a>/gi`
        static let link = WebRegex("<\(ci("a"))[^>]*\(ci("href"))=\"([^\"]*)\"[^>]*>(\(dot)*?)</\(ci("a"))>")
        /// `/<p[^>]*>(.*?)<\/p>/gis`
        static let p = WebRegex("<\(ci("p"))[^>]*>([\\s\\S]*?)</\(ci("p"))>")
        /// `/<br\s*\/?>/gi`
        static let br = WebRegex("<\(ci("br"))\(space)*/?>")
        /// `/<hr\s*\/?>/gi`
        static let hr = WebRegex("<\(ci("hr"))\(space)*/?>")
        /// `/<[^>]+>/g`
        static let anyTag = WebRegex("<[^>]+>")
        /// `/\n{3,}/g`
        static let newlineRun = WebRegex("\\n{3,}")
        /// `/\n(?=[ \t]*\r?\n)/g`
        static let newlineBeforeBlankLine = WebRegex("\\n(?=[ \\t]*\\r?\\n)")
        /// `/^<(?:p|h[1-6]|ul|ol|pre|blockquote|hr)(?:\s|>)/i`
        static let blockStart = WebRegex(
            "^<(?:\(ci("p"))|\(ci("h"))[1-6]|\(ci("ul"))|\(ci("ol"))|\(ci("pre"))|\(ci("blockquote"))|\(ci("hr")))(?:\(space)|>)"
        )

        // markdownToHtml
        /// `/[ \t]*<(?:p|h[1-6]|ul|ol|pre|blockquote|hr)(?:\s|>|\/)/iy`
        static let rawBlockAt = WebRegex(
            "[ \\t]*<(?:\(ci("p"))|\(ci("h"))[1-6]|\(ci("ul"))|\(ci("ol"))|\(ci("pre"))|\(ci("blockquote"))|\(ci("hr")))(?:\(space)|>|/)"
        )
        /// `/(?:[ \t]*\r?\n)+/y`
        static let blankLineRunAt = WebRegex("(?:[ \\t]*\\r?\\n)+")
        /// `/\r?\n[ \t]*\r?\n/g`
        static let blankLineFrom = WebRegex("\\r?\\n[ \\t]*\\r?\\n")
        /// `/[ \t]*<pre\b/iy`
        static let preOpenAt = WebRegex("[ \\t]*<\(ci("pre"))\(P.wordEnd)")
        /// `/<\/pre\s*>/gi`
        static let preCloseFrom = WebRegex("</\(ci("pre"))\(space)*>")

        /// ``/```(\w*)\n([\s\S]*?)```/g``
        static let fence = WebRegex("```([A-Za-z0-9_]*)\\n([\\s\\S]*?)```")
        /// `/<pre[\s\S]*?<\/pre>/gi`
        static let preBlock = WebRegex("<\(ci("pre"))[\\s\\S]*?</\(ci("pre"))>")
        /// ``/`([^`]+)`/g``
        static let inlineCode = WebRegex("`([^`]+)`")
        /// `/^(#{4,6}) (.*)$/gm`
        static let mdHeading456 = WebRegex("\(P.lineStart)(#{4,6}) (\(dot)*)\(P.lineEnd)")
        /// `/^### (.*$)/gim`
        static let mdH3 = WebRegex("\(P.lineStart)### (\(dot)*\(P.lineEnd))")
        static let mdH2 = WebRegex("\(P.lineStart)## (\(dot)*\(P.lineEnd))")
        static let mdH1 = WebRegex("\(P.lineStart)# (\(dot)*\(P.lineEnd))")
        /// `/\*\*\*([^*]+)\*\*\*/g`
        static let mdBoldItalic = WebRegex("\\*\\*\\*([^*]+)\\*\\*\\*")
        /// `/\*\*([^*]+)\*\*/g`
        static let mdBold = WebRegex("\\*\\*([^*]+)\\*\\*")
        /// `/\*([^*]+)\*/g`
        static let mdItalic = WebRegex("\\*([^*]+)\\*")
        /// `/~~([^~]+)~~/g`
        static let mdStrike = WebRegex("~~([^~]+)~~")
        /// `/^---$/gim`
        static let mdRule = WebRegex("\(P.lineStart)---\(P.lineEnd)")
        /// `/^&gt; (.*$)/gim`
        static let mdQuote = WebRegex("\(P.lineStart)&\(ci("gt")); (\(dot)*\(P.lineEnd))")
        /// `/^- \[([ xX])\] (.*)$/gim`
        static let mdTask = WebRegex("\(P.lineStart)- \\[([ xX])\\] (\(dot)*)\(P.lineEnd)")
        /// `/(?:<li data-type="taskItem"[^>]*>.*?<\/li>\n?)+/g`
        static let mdTaskRun = WebRegex("(?:<li data-type=\"taskItem\"[^>]*>\(dot)*?</li>\\n?)+")
        /// `/^- (?!\[[ xX]\])(.*)$/gim`
        static let mdBullet = WebRegex("\(P.lineStart)- (?!\\[[ xX]\\])(\(dot)*)\(P.lineEnd)")
        /// `/(?:<li>(?!<p>).*<\/li>\n?)+/g`
        static let mdBulletRun = WebRegex("(?:<li>(?!<p>)\(dot)*</li>\\n?)+")
        /// `/^\d+\. (.*$)/gim`
        static let mdNumbered = WebRegex("\(P.lineStart)[0-9]+\\. (\(dot)*\(P.lineEnd))")
        /// `/(?:<li data-ordered>.*?<\/li>\n?)+/g`
        static let mdNumberedRun = WebRegex("(?:<li data-ordered>\(dot)*?</li>\\n?)+")
        /// `/\[([^\]]+)\]\(([^)]+)\)/g`
        static let mdLink = WebRegex("\\[([^\\]]+)\\]\\(([^)]+)\\)")
        /// `/\n+(?=<\/?(?:li|ul|ol|blockquote|pre|h[1-6]|hr|p)\b)/g`
        static let structuralNewlines = WebRegex("\\n+(?=</?(?:li|ul|ol|blockquote|pre|h[1-6]|hr|p)\(P.wordEnd))")
        /// `/\uE000FENCE(\d+)\uE000/g`
        static let fencePlaceholder = WebRegex("\u{E000}FENCE([0-9]+)\u{E000}")
    }
}
