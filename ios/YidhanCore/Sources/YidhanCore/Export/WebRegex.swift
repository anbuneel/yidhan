import Foundation

/// A JavaScript regular expression, run on ICU, for the patterns the Markdown export
/// ports from the web (`htmlToMarkdown` in `src/utils/exportImport.ts`, `markdownToHtml`
/// in `src/utils/markdownToHtml.ts`).
///
/// ICU and JavaScript read some syntax differently. The patterns here avoid each
/// difference rather than rely on it:
///
/// - `.` is never written. ICU's skips more line terminators than JavaScript's (`\v`,
///   `\f`, U+0085). `Pattern.dot` is JavaScript's `.`; `[\s\S]` is `.` under the `s` flag.
/// - `\s` is `Pattern.space`, JavaScript's set. ICU's adds U+0085 and drops U+FEFF.
/// - `\d`, `\w` and `\b` are ASCII in JavaScript and Unicode in ICU: written as ASCII
///   classes and lookaheads.
/// - No `i` flag. ICU folds case fully (the Kelvin sign matches `k`); JavaScript without
///   `u` does not. Each letter is written as a class, `[hH]`, with `Pattern.ci`.
/// - No `^` or `$` in multiline mode: ICU counts other line ends and reads CR LF as one.
///   `Pattern.lineStart` and `Pattern.lineEnd` are JavaScript's.
///
/// Matching works on UTF-16, as JavaScript does, through `NSString`.
struct WebRegex: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String) {
        // The patterns are constants in this file: a bad one is a programming error.
        regex = try! NSRegularExpression(pattern: pattern, options: [])
    }

    /// `string.replace(regex /g, fn)`. `groups[0]` is the match; a group that did not
    /// take part is "", as `$n` gives.
    func replaceAll(in string: String, _ transform: ([String]) -> String) -> String {
        replace(in: string, all: true, transform)
    }

    /// `string.replace(regex, fn)` without `g`: the first match only.
    func replaceFirst(in string: String, _ transform: ([String]) -> String) -> String {
        replace(in: string, all: false, transform)
    }

    /// `string.match(regex /g) || []`: every whole match.
    func matches(in string: String) -> [String] {
        let ns = string as NSString
        return regex.matches(in: string, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    /// `regex.test(string)`.
    func test(_ string: String) -> Bool {
        regex.firstMatch(in: string, range: NSRange(location: 0, length: (string as NSString).length)) != nil
    }

    /// A sticky (`y`) match at `position`, in UTF-16 units: where it ends, or nil.
    func matchEnd(in string: NSString, at position: Int) -> Int? {
        guard position <= string.length else { return nil }
        let range = NSRange(location: position, length: string.length - position)
        guard let match = regex.firstMatch(in: string as String, options: [.anchored, .withTransparentBounds], range: range) else { return nil }
        return match.range.location + match.range.length
    }

    /// The first match at or after `position`, in UTF-16 units.
    func firstMatch(in string: NSString, from position: Int) -> NSRange? {
        guard position <= string.length else { return nil }
        let range = NSRange(location: position, length: string.length - position)
        return regex.firstMatch(in: string as String, options: [.withTransparentBounds], range: range)?.range
    }

    private func replace(in string: String, all: Bool, _ transform: ([String]) -> String) -> String {
        let ns = string as NSString
        let full = NSRange(location: 0, length: ns.length)
        let found = all ? regex.matches(in: string, range: full) : regex.firstMatch(in: string, range: full).map { [$0] } ?? []
        guard !found.isEmpty else { return string }
        let out = NSMutableString(capacity: ns.length)
        var cursor = 0
        for match in found {
            out.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            var groups: [String] = []
            groups.reserveCapacity(match.numberOfRanges)
            for index in 0..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : ns.substring(with: range))
            }
            out.append(transform(groups))
            cursor = match.range.location + match.range.length
        }
        out.append(ns.substring(from: cursor))
        return out as String
    }

    /// Pieces for writing JavaScript's meaning in ICU syntax.
    enum Pattern {
        /// JavaScript's `.` without the `s` flag.
        static let dot = #"[^\n\r\u2028\u2029]"#
        /// JavaScript's `\s`.
        static let space = #"[\t\n\u000B\f\r \u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF]"#
        /// `^` under the `m` flag.
        static let lineStart = #"(?:^|(?<=[\n\r\u2028\u2029]))"#
        /// `$` under the `m` flag.
        static let lineEnd = #"(?=[\n\r\u2028\u2029]|\z)"#
        /// `\b` after a word character: the next is not one.
        static let wordEnd = #"(?![A-Za-z0-9_])"#

        /// A word matched as the `i` flag matches ASCII letters: `[dD][aA][tT][aA]-…`.
        /// Only letters change; every other character must need no escaping.
        static func ci(_ word: String) -> String {
            var out = ""
            for character in word {
                if character.isASCII, character.isLetter {
                    out += "[\(character.lowercased())\(character.uppercased())]"
                } else {
                    out.append(character)
                }
            }
            return out
        }
    }
}

/// String operations with JavaScript's results, on UTF-16 units.
enum JSString {
    /// `String.prototype.trim`: JavaScript's white space and line terminators, from both
    /// ends. Swift's `.whitespacesAndNewlines` differs (U+0085, U+FEFF), and trimming
    /// by `Character` would keep a space that a combining mark follows.
    static func trim(_ string: String) -> String {
        let units = Array(string.utf16)
        var start = 0
        var end = units.count
        while start < end, isSpace(units[start]) { start += 1 }
        while end > start, isSpace(units[end - 1]) { end -= 1 }
        if start == 0, end == units.count { return string }
        return String(decoding: units[start..<end], as: UTF16.self)
    }

    static func isSpace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        case 0x2000...0x200A: true
        default: false
        }
    }

    /// `string.split(separator)` for a non-empty separator.
    static func split(_ string: String, _ separator: String) -> [String] {
        let ns = string as NSString
        var parts: [String] = []
        var cursor = 0
        while true {
            let found = ns.range(of: separator, options: .literal, range: NSRange(location: cursor, length: ns.length - cursor))
            if found.location == NSNotFound { break }
            parts.append(ns.substring(with: NSRange(location: cursor, length: found.location - cursor)))
            cursor = found.location + found.length
        }
        parts.append(ns.substring(from: cursor))
        return parts
    }

    /// `string.replace(/literal/g, replacement)`, unit for unit (no canonical
    /// equivalence, which Foundation applies unless asked not to).
    static func replaceAll(_ string: String, _ target: String, with replacement: String) -> String {
        string.replacingOccurrences(of: target, with: replacement, options: .literal)
    }

    /// `string.startsWith(prefix)`, unit for unit.
    static func startsWith(_ string: String, _ prefix: String) -> Bool {
        string.utf16.starts(with: prefix.utf16)
    }
}
