import Foundation

/// The title and one line of preview a library row shows, after the web's list row
/// (`NoteRow.tsx`, `useNotePreview` in `src/hooks/useNoteItem.ts`, `noteFirstLine.ts`).
///
/// - A note with a title shows it as stored. Titles are plain text, shown as text.
/// - An untitled note shows the first line of its body, cut near 80 characters at a word
///   end with an ellipsis, and its preview starts at the second line. Display only:
///   nothing is written to the note.
/// - The preview is plain text, at most 160 characters, ending in "..." when cut.
/// - A note with neither title nor body shows "Untitled"; a note with no preview shows
///   "No content", unless its first line stands in for the title.
///
/// One difference from the web: the web reads plain text with `textContent`, which runs
/// the text of two blocks together ("onetwo"). Here blocks are joined with a space.
public struct NotePreview: Equatable, Sendable {
    /// The title to show. Never empty.
    public let title: String
    /// One line of plain text. May be empty.
    public let preview: String

    public static let untitled = "Untitled"
    public static let noContent = "No content"
    public static let firstLineMaxCharacters = 80
    public static let previewMaxCharacters = 160
    /// Only this much of a long body is parsed: a row needs its first lines only.
    static let parsedPrefixCharacters = 20_000

    public init(title: String, preview: String) {
        self.title = title
        self.preview = preview
    }

    public static func make(title: String, content: String) -> NotePreview {
        let lines = textLines(of: content)
        var rest = lines[...]
        let shownTitle: String
        var previewFallback = noContent
        if !title.isEmpty {
            shownTitle = title
        } else if let first = rest.first {
            shownTitle = capFirstLine(first)
            rest = rest.dropFirst()
            previewFallback = ""
        } else {
            shownTitle = untitled
        }
        let body = rest.joined(separator: " ")
        let preview: String
        if body.isEmpty {
            preview = previewFallback
        } else if body.count > previewMaxCharacters {
            // A cut that lands after a space would leave "word ..."; close it up.
            let cut = String(body.prefix(previewMaxCharacters)).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            preview = cut + "..."
        } else {
            preview = body
        }
        return NotePreview(title: shownTitle, preview: preview)
    }

    /// The body's text as lines: one per block, split at hard breaks and at newlines in
    /// code. Whitespace collapsed, empty lines dropped.
    static func textLines(of content: String) -> [String] {
        let html = content.count > parsedPrefixCharacters ? String(content.prefix(parsedPrefixCharacters)) : content
        guard let document = try? NoteHTMLParser.parse(html) else { return [] }
        var lines: [String] = []
        collect(document.blocks, into: &lines)
        return lines.compactMap { line in
            let clean = line.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return clean.isEmpty ? nil : clean
        }
    }

    private static func collect(_ blocks: [NoteBlock], into lines: inout [String]) {
        for block in blocks {
            switch block {
            case .paragraph(let paragraph): addInline(paragraph.content, into: &lines)
            case .heading(let heading): addInline(heading.content, into: &lines)
            case .looseInline(let content): addInline(content, into: &lines)
            case .codeBlock(let code): lines.append(contentsOf: code.text.components(separatedBy: "\n"))
            case .blockquote(let quote): collect(quote.blocks, into: &lines)
            case .container(let container): collect(container.blocks, into: &lines)
            case .bulletList(let list), .orderedList(let list):
                for item in list.items { collect(item.blocks, into: &lines) }
            case .taskList(let list):
                for item in list.items { collect(item.blocks, into: &lines) }
            case .horizontalRule: break
            }
        }
    }

    private static func addInline(_ content: [NoteInline], into lines: inout [String]) {
        lines.append(contentsOf: InlineRun.plainText(for: content).components(separatedBy: "\n"))
    }

    /// `capLength` in `noteFirstLine.ts`: longer lines are cut at a word end past the
    /// halfway mark, trailing punctuation dropped, and "…" added.
    static func capFirstLine(_ text: String) -> String {
        // The web counts UTF-16 code units.
        guard text.utf16.count > firstLineMaxCharacters else { return text }
        // Whole characters only, so an emoji is never split in half.
        var cut = ""
        var units = 0
        for character in text {
            units += character.utf16.count
            if units > firstLineMaxCharacters { break }
            cut.append(character)
        }
        if let lastSpace = cut.lastIndex(of: " "), cut.utf16.distance(from: cut.startIndex, to: lastSpace) > firstLineMaxCharacters / 2 {
            cut = String(cut[..<lastSpace])
        }
        while let last = cut.last, last.isWhitespace || ".,;:!?-".contains(last) {
            cut.removeLast()
        }
        return cut + "…"
    }
}
