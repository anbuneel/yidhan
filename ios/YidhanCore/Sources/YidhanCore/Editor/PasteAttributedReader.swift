import CoreText
import Foundation

extension PasteSlice {
    /// Rich text with no HTML beside it (RTF or RTFD from Notes, Pages or Word), read into
    /// the v1 subset. A browser would be handed HTML for the same copy; iOS apps often
    /// give RTF only, so this reads what RTF can say about v1:
    ///
    /// - A line break, U+2029 or a carriage return ends a paragraph; U+2028 is a hard
    ///   break. Runs of line breaks are one, as in a plain-text paste.
    /// - Bold and italic come from the font's traits; underline and strike from the
    ///   underline and strikethrough styles (171-1), except underline on a link, which is
    ///   the link's look. A link keeps its target when an HTML paste of the same link
    ///   would (171-2). Fonts, sizes, colours, background colours, attachments (images,
    ///   files) and every other attribute are dropped. RTF has no inline code or highlight
    ///   the web would read as such.
    /// - A paragraph that starts with a list marker as RTF writes it ("\t•\t", "\t1.\t")
    ///   becomes a bullet or numbered item, marker removed.
    /// - U+FFFC, the attachment character, is dropped.
    ///
    /// The result then goes through the web's paste rules for marks, as an HTML paste does.
    public static func attributed(_ text: NSAttributedString) -> PasteSlice {
        let string = text.string as NSString
        // Nothing but attachments (an image or a file): nothing to paste, so a selection
        // is left alone.
        guard string.replacingOccurrences(of: "\u{FFFC}", with: "").count > 0 else { return PasteSlice(blocks: []) }
        var blocks: [Block] = []
        var current: [EditableInline] = []
        var previousWasBreak = false
        var listNumber = 0
        var lastListKind: EditorListKind?

        func finishParagraph() {
            var kind = EditorBlockKind.paragraph
            var inlines = NoteHTMLSerializer.normalized(current)
            if let (listKind, markerLength) = listMarker(inlines) {
                inlines = dropPrefix(markerLength, from: inlines)
                if lastListKind != listKind { listNumber += 1 }
                lastListKind = listKind
                kind = listKind.item(list: listNumber)
            } else {
                lastListKind = nil
            }
            blocks.append(Block(kind: kind, inlines: inlines))
            current = []
        }

        text.enumerateAttributes(in: NSRange(location: 0, length: string.length), options: []) { attributes, range, _ in
            let marks = Self.marks(attributes)
            var run = String.UnicodeScalarView()
            func flushRun() {
                if !run.isEmpty { current.append(.text(String(run), marks)) }
                run = String.UnicodeScalarView()
            }
            for scalar in string.substring(with: range).unicodeScalars {
                switch scalar {
                case "\n", "\r", "\u{2029}":
                    flushRun()
                    if !previousWasBreak { finishParagraph() }
                    previousWasBreak = true
                    continue
                case "\u{2028}":
                    flushRun()
                    current.append(.hardBreak(marks))
                case "\u{FFFC}":
                    break
                default:
                    run.append(scalar)
                }
                previousWasBreak = false
            }
            flushRun()
        }
        // A trailing line break gives an empty last paragraph, as in a plain-text paste.
        if !current.isEmpty || previousWasBreak || blocks.isEmpty { finishParagraph() }
        return PasteMarkRules.apply(to: PasteSlice(blocks: blocks).readingLinkOnPaste())
    }

    /// `.font`, which Foundation alone does not name. The same on iOS and macOS.
    static let fontKey = NSAttributedString.Key("NSFont")
    /// `.underlineStyle`, `.strikethroughStyle` and `.link`, named as `fontKey` is.
    static let underlineKey = NSAttributedString.Key("NSUnderline")
    static let strikethroughKey = NSAttributedString.Key("NSStrikethrough")
    static let linkKey = NSAttributedString.Key("NSLink")

    private static func marks(_ attributes: [NSAttributedString.Key: Any]) -> EditableMarks {
        var marks: EditableMarks = []
        if let value = attributes[fontKey], CFGetTypeID(value as AnyObject) == CTFontGetTypeID() {
            let traits = CTFontGetSymbolicTraits(value as! CTFont)
            if traits.contains(.traitBold) { marks.insert(.bold) }
            if traits.contains(.traitItalic) { marks.insert(.italic) }
        }
        if isSet(attributes[underlineKey]), attributes[linkKey] == nil { marks.insert(.underline) }
        if isSet(attributes[strikethroughKey]) { marks.insert(.strike) }
        if let href = linkHref(attributes[linkKey]) { marks = marks.adding(.link(href)) }
        return marks
    }

    /// A link's target as the HTML reader would keep it from `<a href>`, or nil.
    private static func linkHref(_ value: Any?) -> String? {
        let raw: String
        if let url = value as? URL {
            raw = url.absoluteString
        } else if let text = value as? String {
            raw = text
        } else {
            return nil
        }
        guard !raw.isEmpty, LinkHref.tiptapAllows(raw) else { return nil }
        let href = LinkHref.javaScriptTrimmed(raw)
        return LinkHref.isKeptByWeb(href) ? href : nil
    }

    /// A style number other than 0 (`NSUnderlineStyle` is an option set; 0 is none).
    private static func isSet(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return number.intValue != 0
    }

    /// "\t•\t", "•\t", "\t1.\t", "1)\t" and the like at the start of a paragraph.
    private static func listMarker(_ inlines: [EditableInline]) -> (EditorListKind, Int)? {
        guard case .text(let first, _)? = inlines.first else { return nil }
        let pattern = /^\t?(?:([•◦▪▫‣⁃–\-*])|(\d{1,3})[.)])\t/
        guard let match = first.prefixMatch(of: pattern) else { return nil }
        let length = first[match.range].utf16.count
        return (match.output.1 != nil ? .bullet : .ordered, length)
    }

    private static func dropPrefix(_ units: Int, from inlines: [EditableInline]) -> [EditableInline] {
        guard case .text(let first, let marks)? = inlines.first else { return inlines }
        let rest = (first as NSString).substring(from: units)
        var result = Array(inlines.dropFirst())
        if !rest.isEmpty { result.insert(.text(rest, marks), at: 0) }
        return result
    }
}
