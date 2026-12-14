import Foundation

/// The web's Markdown paste: plain text that looks like Markdown is turned into HTML
/// (`markdownToHtml` in `src/utils/markdownToHtml.ts`) and read as HTML with whitespace
/// kept (`handlePaste` in `src/components/RichTextEditor.tsx`). Ported pattern for
/// pattern, in the same order, because each step works on the last one's output.
///
/// The HTML it writes can hold code, links, strike, quotes, rules and task lists. The
/// HTML reader keeps only the v1 part of it and leaves the rest as text.
enum PasteMarkdown {
    /// `isMarkdownClipboardText` in `RichTextEditor.tsx`.
    static func looksLikeMarkdown(_ text: String) -> Bool {
        matches(#"(^|\n)[\#(PasteText.jsWhitespace)]*(?:#{1,6}[\#(PasteText.jsWhitespace)]|>|[-*+][\#(PasteText.jsWhitespace)]|\d+\.[\#(PasteText.jsWhitespace)]|```|---[\#(PasteText.jsWhitespace)]*$)"#, in: text, options: [.anchorsMatchLines])
            || matches(#"(?:\*\*[^*]+\*\*|~~[^~]+~~|`[^`]+`|\[[^\]]+\]\([^)]+\))"#, in: text)
    }

    /// `markdownToHtml`. A leading raw-HTML block is read as HTML, block by block, as the
    /// web does; the web sanitizes each block first, and the HTML reader keeps only text
    /// and the v1 elements of it anyway.
    static func html(from markdown: String) -> String {
        let md = markdown as NSString
        var position = skipBlankLines(md, 0)
        guard startsRawBlock(md, position) else { return convertBody(markdown) }
        var parts: [String] = []
        while position < md.length, startsRawBlock(md, position) {
            let end = rawBlockEnd(md, position)
            parts.append(md.substring(with: NSRange(location: position, length: end - position)).trimmingCharacters(in: .whitespacesAndNewlines))
            position = skipBlankLines(md, end)
        }
        if position < md.length { parts.append(convertBody(md.substring(from: position))) }
        return parts.joined()
    }

    // MARK: Raw blocks

    private static func startsRawBlock(_ md: NSString, _ position: Int) -> Bool {
        anchoredMatch(#"[ \t]*<(?:p|h[1-6]|ul|ol|pre|blockquote|hr)(?:\s|>|/)"#, md, position, options: [.caseInsensitive]) != nil
    }

    private static func skipBlankLines(_ md: NSString, _ position: Int) -> Int {
        anchoredMatch(#"(?:[ \t]*\r?\n)+"#, md, position).map(NSMaxRange) ?? position
    }

    private static func rawBlockEnd(_ md: NSString, _ position: Int) -> Int {
        if anchoredMatch(#"[ \t]*<pre\b"#, md, position, options: [.caseInsensitive]) != nil {
            let closing = try! NSRegularExpression(pattern: #"</pre\s*>"#, options: [.caseInsensitive])
            let found = closing.firstMatch(in: md as String, range: NSRange(location: position, length: md.length - position))
            return found.map { NSMaxRange($0.range) } ?? md.length
        }
        let blank = try! NSRegularExpression(pattern: #"\r?\n[ \t]*\r?\n"#)
        let found = blank.firstMatch(in: md as String, range: NSRange(location: position, length: md.length - position))
        return found?.range.location ?? md.length
    }

    private static func anchoredMatch(_ pattern: String, _ md: NSString, _ position: Int, options: NSRegularExpression.Options = []) -> NSRange? {
        let regex = try! NSRegularExpression(pattern: pattern, options: options)
        return regex.firstMatch(in: md as String, options: [.anchored], range: NSRange(location: position, length: md.length - position))?.range
    }

    // MARK: The body

    // swiftlint:disable:next function_body_length
    private static func convertBody(_ markdown: String) -> String {
        var html = markdown
        html = html.replacingOccurrences(of: "&", with: "&amp;")
        html = html.replacingOccurrences(of: "<", with: "&lt;")
        html = html.replacingOccurrences(of: ">", with: "&gt;")

        html = replace(#"```(\w*)\n([\s\S]*?)```"#, in: html) { groups in
            var code = groups[2]
            if code.hasSuffix("\n") { code.removeLast() }
            return "<pre><code>\(code)</code></pre>"
        }
        var fenced: [String] = []
        html = replace(#"<pre[\s\S]*?</pre>"#, in: html, options: [.caseInsensitive]) { groups in
            fenced.append(groups[0])
            return "\u{E000}FENCE\(fenced.count - 1)\u{E000}"
        }

        html = replace(#"`([^`]+)`"#, in: html) { "<code>\($0[1])</code>" }

        html = replace(#"^(#{4,6}) (.*)$"#, in: html, options: [.anchorsMatchLines]) { groups in
            let level = (groups[1] as NSString).length
            return "<h\(level)>\(groups[2])</h\(level)>"
        }
        html = replace(#"^### (.*$)"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { "<h3>\($0[1])</h3>" }
        html = replace(#"^## (.*$)"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { "<h2>\($0[1])</h2>" }
        html = replace(#"^# (.*$)"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { "<h1>\($0[1])</h1>" }

        html = replace(#"\*\*\*([^*]+)\*\*\*"#, in: html) { "<strong><em>\($0[1])</em></strong>" }
        html = replace(#"\*\*([^*]+)\*\*"#, in: html) { "<strong>\($0[1])</strong>" }
        html = replace(#"\*([^*]+)\*"#, in: html) { "<em>\($0[1])</em>" }
        html = replace(#"~~([^~]+)~~"#, in: html) { "<s>\($0[1])</s>" }
        html = replace(#"^---$"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { _ in "<hr>" }
        html = replace(#"^&gt; (.*$)"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { "<blockquote>\($0[1])</blockquote>" }

        html = replace(#"^- \[([ xX])\] (.*)$"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { groups in
            "<li data-type=\"taskItem\" data-checked=\"\(groups[1].lowercased() == "x")\"><p>\(groups[2])</p></li>"
        }
        html = replace(#"(?:<li data-type="taskItem"[^>]*>.*?</li>\n?)+"#, in: html) { groups in
            "<ul data-type=\"taskList\">\(trailingNewlines(groups[0]))</ul>\n"
        }
        html = replace(#"^- (?!\[[ xX]\])(.*)$"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { "<li>\($0[1])</li>" }
        html = replace(#"(?:<li>(?!<p>).*</li>\n?)+"#, in: html) { "<ul>\(trailingNewlines($0[0]))</ul>\n" }
        html = replace(#"^\d+\. (.*$)"#, in: html, options: [.anchorsMatchLines, .caseInsensitive]) { "<li data-ordered>\($0[1])</li>" }
        html = replace(#"(?:<li data-ordered>.*?</li>\n?)+"#, in: html) { "<ol>\(trailingNewlines($0[0]))</ol>\n" }
        html = html.replacingOccurrences(of: " data-ordered", with: "")
        html = replace(#"\[([^\]]+)\]\(([^)]+)\)"#, in: html) { "<a href=\"\($0[2])\">\($0[1])</a>" }

        let starts = ["\u{E000}FENCE", "<h", "<ul", "<ol", "<li", "<blockquote", "<pre", "<hr"]
        html = html.components(separatedBy: "\n\n").map { line in
            let trimmed = line.trimmingCharacters(in: jsTrimSet)
            if trimmed.isEmpty { return "" }
            if starts.contains(where: trimmed.hasPrefix) { return trimmed }
            return "<p>\(trimmed)</p>"
        }.joined()

        html = replace(#"\n+(?=</?(?:li|ul|ol|blockquote|pre|h[1-6]|hr|p)\b)"#, in: html) { _ in "" }
        html = html.replacingOccurrences(of: "\n", with: "<br>")
        // Pasted text can already hold a placeholder. The web's `fenced[Number(index)]` is
        // then `undefined`, which `replace` writes as that word; so does this. Never trap.
        return replace(#"\uE000FENCE(\d+)\uE000"#, in: html) { groups in
            guard let index = Int(groups[1]), fenced.indices.contains(index) else { return "undefined" }
            return fenced[index]
        }
    }

    /// `items.replace(/\n+$/, '')`.
    private static func trailingNewlines(_ text: String) -> String {
        var text = text
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    /// `String.prototype.trim`'s set, for `line.trim()`.
    static let jsTrimSet = CharacterSet(charactersIn: "\t\n\u{0B}\u{0C}\r \u{A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")

    // MARK: Regex helpers

    private static func matches(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> Bool {
        let regex = try! NSRegularExpression(pattern: pattern, options: options)
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// `text.replace(/pattern/g, (match, ...groups) => …)`. An unmatched group is "".
    private static func replace(_ pattern: String, in text: String, options: NSRegularExpression.Options = [], with transform: ([String]) -> String) -> String {
        let regex = try! NSRegularExpression(pattern: pattern, options: options)
        let string = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            result += string.substring(with: NSRange(location: last, length: match.range.location - last))
            let groups = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : string.substring(with: range)
            }
            result += transform(groups)
            last = NSMaxRange(match.range)
        }
        result += string.substring(from: last)
        return result
    }
}
