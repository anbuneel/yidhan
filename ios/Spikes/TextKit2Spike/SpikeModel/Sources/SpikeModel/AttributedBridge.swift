import Foundation

// How the model lives in a text storage. One block (or list item) is one paragraph,
// ended by "\n". A hard break is U+2028 LINE SEPARATOR, so it stays inside its
// paragraph. Meaning lives in the semantic attributes below; fonts, colours and list
// markers are derived from them by the text view and never read back.
//
// A paragraph's block is read from its "\n" terminator. The last paragraph has no
// terminator, so it is read from its first character, and an empty last paragraph is a
// plain paragraph. That is why a document that ends in an empty heading or an empty list
// item cannot be held, and the round trip refuses it.

public extension NSAttributedString.Key {
    /// "p", "h1", "h2", "h3", "ul" or "ol".
    static let spikeBlock = NSAttributedString.Key("yidhan.spike.block")
    /// Int. Paragraphs of one list share it, so two adjacent lists stay two lists.
    static let spikeListID = NSAttributedString.Key("yidhan.spike.listID")
    static let spikeBold = NSAttributedString.Key("yidhan.spike.bold")
    static let spikeItalic = NSAttributedString.Key("yidhan.spike.italic")
}

public enum AttributedBridge {
    public static let hardBreak: Character = "\u{2028}"

    /// What an empty text storage means. A stored note can be "" or "<p></p>"; both open
    /// as an empty text view, so the editor remembers which one it loaded.
    public enum EmptyForm: Sendable { case noBlocks, oneEmptyParagraph }

    public static func emptyForm(of doc: SpikeDocument) -> EmptyForm {
        doc.blocks.isEmpty ? .noBlocks : .oneEmptyParagraph
    }

    public static func attributedString(from doc: SpikeDocument) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var nextListID = 1
        var paragraphs: [(block: String, listID: Int?, content: [Inline])] = []
        for block in doc.blocks {
            switch block {
            case let .paragraph(c): paragraphs.append(("p", nil, c))
            case let .heading(level, c): paragraphs.append(("h\(level)", nil, c))
            case let .list(kind, items):
                for item in items { paragraphs.append((kind.rawValue, nextListID, item)) }
                nextListID += 1
            }
        }
        for (index, para) in paragraphs.enumerated() {
            var blockAttrs: [NSAttributedString.Key: Any] = [.spikeBlock: para.block]
            if let id = para.listID { blockAttrs[.spikeListID] = id }
            for inline in para.content {
                var attrs = blockAttrs
                let text: String
                let marks: [Mark]
                switch inline {
                case let .text(s, m): text = s; marks = m
                case let .hardBreak(m): text = String(hardBreak); marks = m
                }
                if marks.contains(.bold) { attrs[.spikeBold] = true }
                if marks.contains(.italic) { attrs[.spikeItalic] = true }
                out.append(NSAttributedString(string: text, attributes: attrs))
            }
            if index < paragraphs.count - 1 {
                out.append(NSAttributedString(string: "\n", attributes: blockAttrs))
            }
        }
        return out
    }

    public static func document(from text: NSAttributedString, emptyForm: EmptyForm) -> SpikeDocument {
        let ns = text.string as NSString
        if ns.length == 0 {
            return SpikeDocument(blocks: emptyForm == .noBlocks ? [] : [.paragraph([])])
        }
        var blocks: [Block] = []
        var start = 0
        var currentList: (kind: ListKind, id: Int, items: [[Inline]])?

        func flushList() {
            if let l = currentList { blocks.append(.list(l.kind, items: l.items)) }
            currentList = nil
        }

        while start <= ns.length {
            let nl = ns.range(of: "\n", range: NSRange(location: start, length: ns.length - start))
            let end = nl.location == NSNotFound ? ns.length : nl.location
            let contentRange = NSRange(location: start, length: end - start)
            let attrIndex: Int? = nl.location != NSNotFound ? end : (contentRange.length > 0 ? start : nil)
            let block = attrIndex.flatMap { text.attribute(.spikeBlock, at: $0, effectiveRange: nil) as? String } ?? "p"
            let listID = attrIndex.flatMap { text.attribute(.spikeListID, at: $0, effectiveRange: nil) as? Int } ?? 0
            let content = inlines(text, contentRange)

            if let kind = ListKind(rawValue: block) {
                if let l = currentList, l.kind == kind, l.id == listID {
                    currentList!.items.append(content)
                } else {
                    flushList()
                    currentList = (kind, listID, [content])
                }
            } else {
                flushList()
                if block.hasPrefix("h"), let level = Int(block.dropFirst()), (1...3).contains(level) {
                    blocks.append(.heading(level: level, content))
                } else {
                    blocks.append(.paragraph(content))
                }
            }
            if nl.location == NSNotFound { break }
            start = end + 1
        }
        flushList()
        return SpikeDocument(blocks: blocks)
    }

    static func inlines(_ text: NSAttributedString, _ range: NSRange) -> [Inline] {
        var out: [Inline] = []
        guard range.length > 0 else { return out }
        text.enumerateAttributes(in: range) { attrs, runRange, _ in
            var marks: [Mark] = []
            if attrs[.spikeBold] as? Bool == true { marks.append(.bold) }
            if attrs[.spikeItalic] as? Bool == true { marks.append(.italic) }
            let run = (text.string as NSString).substring(with: runRange)
            var buffer = ""
            for ch in run {
                if ch == hardBreak {
                    if !buffer.isEmpty { out.append(.text(buffer, marks: marks)); buffer = "" }
                    out.append(.hardBreak(marks: marks))
                } else {
                    buffer.append(ch)
                }
            }
            if !buffer.isEmpty { out.append(.text(buffer, marks: marks)) }
        }
        return normalized(out)
    }
}

/// The round trip the spike proves: stored HTML → model → text storage → model → HTML,
/// compared as UTF-8 bytes. Anything outside the subset, or anything the text storage
/// cannot hold, is refused rather than rewritten.
public enum RoundTrip {
    public enum Result: Equatable, Sendable {
        case editable(SpikeDocument)
        case notEditable(String)
    }

    public static func check(_ html: String) -> Result {
        let doc: SpikeDocument
        do {
            doc = try StoredHTMLParser.parse(html)
        } catch {
            return .notEditable(error.reason)
        }
        guard Array(StoredHTMLSerializer.serialize(doc).utf8) == Array(html.utf8) else {
            return .notEditable("re-serializing changes the bytes")
        }
        let storage = AttributedBridge.attributedString(from: doc)
        let back = AttributedBridge.document(from: storage, emptyForm: AttributedBridge.emptyForm(of: doc))
        guard Array(StoredHTMLSerializer.serialize(back).utf8) == Array(html.utf8) else {
            return .notEditable("the text view cannot hold this form")
        }
        return .editable(doc)
    }
}
