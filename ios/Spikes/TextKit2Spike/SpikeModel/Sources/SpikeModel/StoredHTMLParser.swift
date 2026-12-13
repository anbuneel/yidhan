// A strict parser for the stored form of the v1 subset. Anything it does not know is
// refused with a reason; nothing is dropped or rewritten. Spike code: 167-2 uses
// SwiftSoup and a real schema model instead.

public struct NotEditable: Error, Equatable, Sendable, CustomStringConvertible {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
    public var description: String { "not editable: \(reason)" }
}

public enum StoredHTMLParser {
    public static func parse(_ html: String) throws(NotEditable) -> SpikeDocument {
        var p = Parser(scalars: Array(html.unicodeScalars))
        return try p.document()
    }
}

private enum Token: Equatable {
    case open(String)
    case close(String)
    case text(String)
}

private struct Parser {
    let scalars: [Unicode.Scalar]
    var i = 0
    var peeked: Token?

    init(scalars: [Unicode.Scalar]) {
        self.scalars = scalars
    }

    mutating func document() throws(NotEditable) -> SpikeDocument {
        var blocks: [Block] = []
        while let token = try next() {
            guard case let .open(tag) = token else {
                if case .text = token { throw NotEditable("text outside a block") }
                throw NotEditable("unexpected closing tag")
            }
            switch tag {
            case "p":
                blocks.append(.paragraph(try inlines(closing: "p")))
            case "h1", "h2", "h3":
                let level = Int(String(tag.dropFirst()))!
                blocks.append(.heading(level: level, try inlines(closing: tag)))
            case "ul", "ol":
                blocks.append(.list(ListKind(rawValue: tag)!, items: try listItems(closing: tag)))
            default:
                throw NotEditable("block <\(tag)> is outside the v1 subset")
            }
        }
        return SpikeDocument(blocks: blocks)
    }

    mutating func listItems(closing: String) throws(NotEditable) -> [[Inline]] {
        var items: [[Inline]] = []
        while true {
            guard let token = try next() else { throw NotEditable("unclosed <\(closing)>") }
            if token == .close(closing) { break }
            guard token == .open("li") else {
                throw NotEditable("a list holds something other than <li>")
            }
            guard try next() == .open("p") else {
                throw NotEditable("a list item does not start with <p>")
            }
            let content = try inlines(closing: "p")
            let after = try next()
            if after == .open("ul") || after == .open("ol") {
                throw NotEditable("nested list")
            }
            guard after == .close("li") else {
                throw NotEditable("a list item holds more than one paragraph")
            }
            items.append(content)
        }
        if items.isEmpty { throw NotEditable("empty list") }
        return items
    }

    /// Inline content up to `</closing>`. Marks nest; their order is checked by the
    /// byte comparison in the round trip, not here.
    mutating func inlines(closing: String) throws(NotEditable) -> [Inline] {
        var out: [Inline] = []
        var stack: [Mark] = []
        while true {
            guard let token = try next() else { throw NotEditable("unclosed <\(closing)>") }
            switch token {
            case let .text(s):
                out.append(.text(s, marks: stack.sorted()))
            case let .open(tag):
                switch tag {
                case "br": out.append(.hardBreak(marks: stack.sorted()))
                case "strong", "em":
                    let mark: Mark = tag == "strong" ? .bold : .italic
                    if stack.contains(mark) { throw NotEditable("<\(tag)> inside itself") }
                    stack.append(mark)
                default:
                    throw NotEditable("inline <\(tag)> is outside the v1 subset")
                }
            case let .close(tag):
                if tag == closing && stack.isEmpty { return normalized(out) }
                let mark: Mark? = tag == "strong" ? .bold : tag == "em" ? .italic : nil
                guard let mark, stack.last == mark else {
                    throw NotEditable("mismatched </\(tag)>")
                }
                stack.removeLast()
            }
        }
    }

    // MARK: Tokens

    mutating func next() throws(NotEditable) -> Token? {
        if let t = peeked { peeked = nil; return t }
        guard i < scalars.count else { return nil }
        if scalars[i] == "<" { return try tag() }
        var s = String.UnicodeScalarView()
        while i < scalars.count, scalars[i] != "<" {
            let c = scalars[i]
            switch c {
            case "&":
                s.append(contentsOf: try entity().unicodeScalars)
                continue
            case "\n", "\r", "\t":
                // ProseMirror collapses these; the stored form never has them in text.
                throw NotEditable("raw newline or tab in text")
            case "\u{2028}", "\u{2029}":
                // The text view uses U+2028 for <br>.
                throw NotEditable("line or paragraph separator in text")
            case ">":
                throw NotEditable("unescaped > in text")
            default:
                s.append(c)
            }
            i += 1
        }
        return .text(String(s))
    }

    /// Only the entities innerHTML writes in text: &amp; &lt; &gt; &nbsp;. Any other is
    /// refused, because re-serializing would change the bytes.
    mutating func entity() throws(NotEditable) -> String {
        let known: [(String, String)] = [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", "\u{00A0}")]
        for (name, value) in known where matches(name) {
            i += name.unicodeScalars.count
            return value
        }
        throw NotEditable("entity outside &amp; &lt; &gt; &nbsp;")
    }

    func matches(_ literal: String) -> Bool {
        var j = i
        for c in literal.unicodeScalars {
            guard j < scalars.count, scalars[j] == c else { return false }
            j += 1
        }
        return true
    }

    mutating func tag() throws(NotEditable) -> Token {
        i += 1 // <
        var closing = false
        if i < scalars.count, scalars[i] == "/" { closing = true; i += 1 }
        var name = ""
        while i < scalars.count, scalars[i] != ">" {
            let c = scalars[i]
            if c == " " || c == "/" || c == "\n" || c == "\t" {
                if c == "/" { throw NotEditable("self-closing tag form (<br />)") }
                throw NotEditable("attribute on <\(name)>")
            }
            if c == "!" { throw NotEditable("comment or doctype") }
            name.unicodeScalars.append(c)
            i += 1
        }
        guard i < scalars.count else { throw NotEditable("unterminated tag") }
        i += 1 // >
        guard !name.isEmpty, name == name.lowercased() else {
            throw NotEditable("tag name not in stored form")
        }
        if closing {
            if name == "br" { throw NotEditable("</br>") }
            return .close(name)
        }
        return .open(name)
    }
}
