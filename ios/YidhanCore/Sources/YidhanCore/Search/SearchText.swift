import Foundation

/// Text rules for search, written to behave as the web's JavaScript does.
///
/// JavaScript compares strings by UTF-16 code unit. Swift's `String ==`, `hasPrefix` and
/// hashing treat composed and decomposed forms as equal ("é" and "e" + U+0301). The web
/// does not, so search here works on code units and code points, never on `Character`.
/// A composed and a decomposed word are different words, as they are on the web.
public enum SearchText {
    // MARK: Case and whitespace

    /// JavaScript's `toLowerCase`: the Unicode default lowercase mapping, no locale.
    /// One known difference: JavaScript lowers a final capital sigma to "ς"; this lowers
    /// every capital sigma to "σ".
    public static func lowercased(_ text: String) -> String {
        text.lowercased()
    }

    /// The JavaScript `\s` class, for one UTF-16 code unit.
    static func isJSWhitespace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    /// JavaScript's `String.prototype.trim`.
    static func jsTrim(_ text: String) -> String {
        let units = Array(text.utf16)
        var start = 0
        var end = units.count
        while start < end, isJSWhitespace(units[start]) { start += 1 }
        while end > start, isJSWhitespace(units[end - 1]) { end -= 1 }
        if start == 0 && end == units.count { return text }
        return String(decoding: units[start..<end], as: UTF16.self)
    }

    // MARK: MiniSearch's tokenizer

    /// MiniSearch splits text on `/[\n\r\p{Z}\p{P}]+/u`: newlines, every space separator
    /// and every punctuation mark. A tab is neither, so it does not split, as on the web.
    static func isTokenSeparator(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\n" || scalar == "\r" { return true }
        switch scalar.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation:
            return true
        default:
            return false
        }
    }

    /// `text.split(SPACE_OR_PUNCTUATION)`, with JavaScript's empty strings at the ends:
    /// `",a."` gives `["", "a", ""]` and `""` gives `[""]`. MiniSearch counts those empty
    /// strings in a field's length, so they matter to the score.
    static func rawTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = String.UnicodeScalarView()
        var inSeparator = false
        for scalar in text.unicodeScalars {
            if isTokenSeparator(scalar) {
                if !inSeparator {
                    tokens.append(String(current))
                    current = String.UnicodeScalarView()
                    inSeparator = true
                }
            } else {
                current.append(scalar)
                inSeparator = false
            }
        }
        tokens.append(String(current))
        return tokens
    }

    /// The terms MiniSearch searches for: the raw tokens, lowercased, empty ones dropped.
    static func terms(_ text: String) -> [String] {
        rawTokens(text).compactMap { token in
            token.isEmpty ? nil : lowercased(token)
        }
    }

    // MARK: Plain text from stored HTML

    /// The note's text for the index, after the web's `htmlToPlainText` (DOMPurify with
    /// no tags allowed, then `textContent`): tags dropped, entities decoded, the text of
    /// scripts and styles left out.
    ///
    /// One deliberate difference: `textContent` runs two blocks together, so
    /// `<p>apple</p><p>pear</p>` becomes "applepear" on the web and a search for "pear"
    /// misses it. Here a newline goes between blocks, so each word stays a word.
    public static func plainText(fromHTML html: String) -> String {
        var output = String.UnicodeScalarView()
        var pendingBreak = false
        var skipping: String?
        let scalars = Array(html.unicodeScalars)
        var index = 0

        func appendText(_ scalar: Unicode.Scalar) {
            if pendingBreak {
                if !output.isEmpty { output.append("\n") }
                pendingBreak = false
            }
            output.append(scalar)
        }

        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "<", let tag = readTag(scalars, at: index) {
                index = tag.end
                if let name = skipping {
                    if tag.closing && tag.name == name { skipping = nil }
                    continue
                }
                if tag.name.isEmpty { continue } // a comment or a doctype
                if !tag.closing, !tag.selfClosing, skippedContent.contains(tag.name) {
                    skipping = tag.name
                    continue
                }
                if blockTags.contains(tag.name) { pendingBreak = true }
                continue
            }
            if skipping != nil {
                index += 1
                continue
            }
            if scalar == "&", let entity = readEntity(scalars, at: index) {
                entity.text.forEach(appendText)
                index = entity.end
                continue
            }
            appendText(scalar)
            index += 1
        }
        return String(output)
    }

    /// Elements whose text DOMPurify drops with them.
    private static let skippedContent: Set<String> = [
        "script", "style", "template", "svg", "math", "noscript", "iframe", "video", "audio",
        "title", "head", "noembed", "noframes", "xmp",
    ]

    /// Elements that start a new line of text.
    private static let blockTags: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "blockquote", "pre",
        "br", "hr", "table", "tr", "td", "th", "dl", "dt", "dd", "section", "article",
        "header", "footer", "figure", "figcaption", "details", "summary",
    ]

    private struct Tag {
        let name: String
        let closing: Bool
        let selfClosing: Bool
        let end: Int
    }

    /// Reads a tag that starts at `start` (a `<`). Returns nil when the `<` is text, as an
    /// HTML parser would read it: not followed by a letter, `/` or `!`.
    private static func readTag(_ scalars: [Unicode.Scalar], at start: Int) -> Tag? {
        var index = start + 1
        guard index < scalars.count else { return nil }
        if scalars[index] == "!" {
            // A comment runs to "-->"; anything else of this kind to the next ">".
            if index + 2 < scalars.count, scalars[index + 1] == "-", scalars[index + 2] == "-" {
                var cursor = index + 3
                while cursor + 2 < scalars.count {
                    if scalars[cursor] == "-", scalars[cursor + 1] == "-", scalars[cursor + 2] == ">" {
                        return Tag(name: "", closing: false, selfClosing: true, end: cursor + 3)
                    }
                    cursor += 1
                }
                return Tag(name: "", closing: false, selfClosing: true, end: scalars.count)
            }
            while index < scalars.count, scalars[index] != ">" { index += 1 }
            return Tag(name: "", closing: false, selfClosing: true, end: min(index + 1, scalars.count))
        }
        var closing = false
        if scalars[index] == "/" {
            closing = true
            index += 1
        }
        guard index < scalars.count, scalars[index].properties.isAlphabetic, scalars[index].isASCII else { return nil }
        var name = String.UnicodeScalarView()
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == ">" || scalar == "/" || scalar.properties.isWhitespace { break }
            name.append(scalar)
            index += 1
        }
        // Attributes: skip to the closing ">", minding quoted values.
        var quote: Unicode.Scalar?
        var selfClosing = false
        while index < scalars.count {
            let scalar = scalars[index]
            if let open = quote {
                if scalar == open { quote = nil }
            } else if scalar == "\"" || scalar == "'" {
                quote = scalar
            } else if scalar == ">" {
                selfClosing = index > start && scalars[index - 1] == "/"
                return Tag(name: String(name).lowercased(), closing: closing, selfClosing: selfClosing, end: index + 1)
            }
            index += 1
        }
        return Tag(name: String(name).lowercased(), closing: closing, selfClosing: selfClosing, end: scalars.count)
    }

    private static let namedEntities: [String: Unicode.Scalar] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
    ]

    /// Decodes `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;`, `&nbsp;` and numeric entities,
    /// the ones a browser's serializer writes. Any other `&` stays as text.
    private static func readEntity(_ scalars: [Unicode.Scalar], at start: Int) -> (text: [Unicode.Scalar], end: Int)? {
        var index = start + 1
        var body = String.UnicodeScalarView()
        while index < scalars.count, index - start <= 10 {
            let scalar = scalars[index]
            if scalar == ";" {
                let name = String(body)
                if let named = namedEntities[name] { return ([named], index + 1) }
                if name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let value: UInt32?
                    if digits.first == "x" || digits.first == "X" {
                        value = UInt32(digits.dropFirst(), radix: 16)
                    } else {
                        value = UInt32(digits, radix: 10)
                    }
                    guard let value else { return nil }
                    // The HTML rule: zero, a surrogate or out of range reads as U+FFFD.
                    let decoded = (value == 0 ? nil : Unicode.Scalar(value)) ?? "\u{FFFD}"
                    return ([decoded], index + 1)
                }
                return nil
            }
            guard scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "#" else { return nil }
            body.append(scalar)
            index += 1
        }
        return nil
    }

    // MARK: Highlights

    /// `findTextMatches` in `src/utils/searchText.ts`: every place a term occurs in the
    /// text, case-insensitive, overlapping matches merged. Offsets are UTF-16 units.
    /// When lowercasing changes the text's length the web's offsets would point at the
    /// wrong letters; here nothing is highlighted instead.
    static func matchRanges(in text: String, terms: [String]) -> [Range<Int>] {
        let lowered = Array(lowercased(text).utf16)
        guard lowered.count == text.utf16.count else { return [] }
        var seen: [[UInt16]] = []
        var matches: [Range<Int>] = []
        for term in terms {
            let needle = Array(lowercased(term).utf16)
            guard !needle.isEmpty, !seen.contains(needle) else { continue }
            seen.append(needle)
            var start = 0
            while start <= lowered.count - needle.count {
                guard let found = firstIndex(of: needle, in: lowered, from: start) else { break }
                matches.append(found..<(found + needle.count))
                start = found + max(needle.count, 1)
            }
        }
        matches.sort { $0.lowerBound != $1.lowerBound ? $0.lowerBound < $1.lowerBound : $0.upperBound > $1.upperBound }
        var merged: [Range<Int>] = []
        for match in matches {
            if let previous = merged.last, match.lowerBound < previous.upperBound {
                merged[merged.count - 1] = previous.lowerBound..<max(previous.upperBound, match.upperBound)
            } else {
                merged.append(match)
            }
        }
        return merged
    }

    private static func firstIndex(of needle: [UInt16], in haystack: [UInt16], from start: Int) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        var index = start
        while index <= haystack.count - needle.count {
            if haystack[index] == needle[0] {
                var matched = true
                for offset in 1..<needle.count where haystack[index + offset] != needle[offset] {
                    matched = false
                    break
                }
                if matched { return index }
            }
            index += 1
        }
        return nil
    }

    /// `highlightSearchText`, as runs of text rather than HTML.
    public static func highlight(_ text: String, terms: [String]) -> [SearchTextRun] {
        let ranges = matchRanges(in: text, terms: terms)
        guard !ranges.isEmpty else { return text.isEmpty ? [] : [SearchTextRun(text: text, isMatch: false)] }
        let units = Array(text.utf16)
        var runs: [SearchTextRun] = []
        var cursor = 0
        for range in ranges {
            if range.lowerBound > cursor {
                runs.append(SearchTextRun(text: String(decoding: units[cursor..<range.lowerBound], as: UTF16.self), isMatch: false))
            }
            runs.append(SearchTextRun(text: String(decoding: units[range], as: UTF16.self), isMatch: true))
            cursor = range.upperBound
        }
        if cursor < units.count {
            runs.append(SearchTextRun(text: String(decoding: units[cursor...], as: UTF16.self), isMatch: false))
        }
        return runs
    }

    /// The text a result's snippet is cut from, on one line. An untitled note shows its
    /// first line as its title, so the snippet skips it, unless the title had to be cut
    /// (`useNotePreview` on the web does the same).
    public static func snippetSource(title: String, content: String) -> String {
        var lines = plainText(fromHTML: content).components(separatedBy: "\n")
        if title.isEmpty, let first = lines.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }) {
            let line = lines[first].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if NotePreview.capFirstLine(line) == line { lines.removeSubrange(...first) }
        }
        return lines.joined(separator: " ")
    }

    /// `buildSearchSnippet`: each match with 24 units of context on both sides, nearby
    /// windows merged, "…" where text was cut, windows joined by a space. Nil when no
    /// term occurs in the text. Window edges never split a surrogate pair.
    public static func snippet(_ text: String, terms: [String], context: Int = 24) -> [SearchTextRun]? {
        let ranges = matchRanges(in: text, terms: terms)
        guard !ranges.isEmpty else { return nil }
        let units = Array(text.utf16)
        var windows: [Range<Int>] = []
        for range in ranges {
            var start = max(0, range.lowerBound - context)
            var end = min(units.count, range.upperBound + context)
            if start > 0, UTF16.isTrailSurrogate(units[start]) { start -= 1 }
            if end < units.count, UTF16.isTrailSurrogate(units[end]) { end += 1 }
            if let previous = windows.last, start <= previous.upperBound {
                windows[windows.count - 1] = previous.lowerBound..<max(previous.upperBound, end)
            } else {
                windows.append(start..<end)
            }
        }
        var runs: [SearchTextRun] = []
        for (position, window) in windows.enumerated() {
            var piece = window.lowerBound > 0 ? "…" : ""
            if position > 0 { piece = " " + piece }
            if !piece.isEmpty { runs.append(SearchTextRun(text: piece, isMatch: false)) }
            runs.append(contentsOf: highlight(String(decoding: units[window], as: UTF16.self), terms: terms))
            if window.upperBound < units.count { runs.append(SearchTextRun(text: "…", isMatch: false)) }
        }
        return runs
    }
}

/// A piece of a highlighted title or snippet.
public struct SearchTextRun: Equatable, Sendable {
    public let text: String
    public let isMatch: Bool

    public init(text: String, isMatch: Bool) {
        self.text = text
        self.isMatch = isMatch
    }
}
