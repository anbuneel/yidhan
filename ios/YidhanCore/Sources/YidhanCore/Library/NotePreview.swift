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
///
/// A card has room for more than one line, so it gets `card`: the same text with one
/// block per line, and a mark before each list item ("•", or "1." in a numbered list).
/// Joined into one run, a list read as a single sentence.
public struct NotePreview: Equatable, Sendable {
    /// The title to show. Never empty.
    public let title: String
    /// One line of plain text. May be empty.
    public let preview: String
    /// The card's preview: one block per line, list items marked. May be empty.
    public let card: String

    public static let untitled = "Untitled"
    public static let noContent = "No content"
    public static let firstLineMaxCharacters = 80
    public static let previewMaxCharacters = 160
    /// A card shows five lines at most; this is enough text to fill them.
    public static let cardMaxCharacters = 400
    static let cardMaxLines = 8
    /// Only this much of a long body is parsed: a row needs its first lines only.
    static let parsedPrefixCharacters = 20_000

    /// `card` defaults to `preview`.
    public init(title: String, preview: String, card: String? = nil) {
        self.title = title
        self.preview = preview
        self.card = card ?? preview
    }

    public static func make(title: String, content: String) -> NotePreview {
        let lines = blockLines(of: content)
        var rest = lines[...]
        let shownTitle: String
        var previewFallback = noContent
        if !title.isEmpty {
            shownTitle = title
        } else if let first = rest.first {
            shownTitle = capFirstLine(first.text)
            rest = rest.dropFirst()
            previewFallback = ""
        } else {
            shownTitle = untitled
        }
        let body = rest.map(\.text).joined(separator: " ")
        let cardBody = rest.prefix(cardMaxLines).map(\.marked).joined(separator: "\n")
        return NotePreview(
            title: shownTitle,
            preview: body.isEmpty ? previewFallback : cap(body, at: previewMaxCharacters),
            card: cardBody.isEmpty ? previewFallback : cap(cardBody, at: cardMaxCharacters)
        )
    }

    private static func cap(_ text: String, at limit: Int) -> String {
        guard text.count > limit else { return text }
        // A cut that lands after a space would leave "word ..."; close it up.
        let cut = String(text.prefix(limit)).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        return cut + "..."
    }

    /// One line of a note's body, with the list mark it is shown with on a card.
    struct Line: Equatable {
        var text: String
        var mark: String?

        var marked: String { mark.map { "\($0) \(text)" } ?? text }
    }

    /// The body's text as lines: one per block, split at hard breaks and at newlines in
    /// code. Whitespace collapsed, empty lines dropped.
    static func textLines(of content: String) -> [String] {
        blockLines(of: content).map(\.text)
    }

    /// As `textLines`, with the first line of each list item marked.
    static func blockLines(of content: String) -> [Line] {
        let html = content.count > parsedPrefixCharacters ? String(content.prefix(parsedPrefixCharacters)) : content
        guard let document = try? NoteHTMLParser.parse(html) else { return [] }
        var lines: [Line] = []
        collect(document.blocks, into: &lines)
        return lines.compactMap { line in
            let clean = line.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return clean.isEmpty ? nil : Line(text: clean, mark: line.mark)
        }
    }

    private static func collect(_ blocks: [NoteBlock], into lines: inout [Line]) {
        for block in blocks {
            switch block {
            case .paragraph(let paragraph): addInline(paragraph.content, into: &lines)
            case .heading(let heading): addInline(heading.content, into: &lines)
            case .looseInline(let content): addInline(content, into: &lines)
            case .codeBlock(let code): lines.append(contentsOf: code.text.components(separatedBy: "\n").map { Line(text: $0) })
            case .blockquote(let quote): collect(quote.blocks, into: &lines)
            case .container(let container): collect(container.blocks, into: &lines)
            case .bulletList(let list):
                for item in list.items { collectItem(item.blocks, mark: "•", into: &lines) }
            case .orderedList(let list):
                // From 1, as the reader numbers: the web sanitizer drops `start`.
                for (index, item) in list.items.enumerated() { collectItem(item.blocks, mark: "\(index + 1).", into: &lines) }
            case .taskList(let list):
                for item in list.items { collectItem(item.blocks, mark: "•", into: &lines) }
            case .horizontalRule: break
            }
        }
    }

    /// An item's lines, the first non-empty one marked.
    private static func collectItem(_ blocks: [NoteBlock], mark: String, into lines: inout [Line]) {
        var itemLines: [Line] = []
        collect(blocks, into: &itemLines)
        if let first = itemLines.firstIndex(where: { !$0.text.allSatisfy(\.isWhitespace) }), itemLines[first].mark == nil {
            itemLines[first].mark = mark
        }
        lines.append(contentsOf: itemLines)
    }

    private static func addInline(_ content: [NoteInline], into lines: inout [Line]) {
        lines.append(contentsOf: InlineRun.plainText(for: content).components(separatedBy: "\n").map { Line(text: $0) })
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
