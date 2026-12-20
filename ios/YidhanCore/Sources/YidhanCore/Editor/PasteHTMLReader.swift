import Foundation
import SwiftSoup

/// Reads pasted HTML into a `PasteSlice`, as ProseMirror's `DOMParser.parseSlice` reads it
/// with the web editor's schema, kept to the v1 subset.
///
/// What it keeps:
/// - `p`, `h1` to `h3`, `ul`, `ol`, `li`, `br`, and checklists: a `ul` with
///   `data-type="taskList"` holds task items, ticked when the `li`'s `data-checked` is
///   empty or "true" (Tiptap's TaskList and TaskItem `parseHTML`, 178-2).
/// - Bold from `strong`, from `b` unless its style says `font-weight: normal`, and from a
///   `font-weight` of `bold`, `bolder` or 500 to 900; `font-weight: 400` clears it.
/// - Italic from `em`, from `i` unless its style says `font-style: normal`, and from
///   `font-style: italic`; `font-style: normal` clears it.
/// - Underline from `u` and from a `text-decoration` holding `underline`; strike from
///   `s`, `del`, `strike` and a `text-decoration` holding `line-through`; inline code
///   from `code`; highlight from `mark`, with its colour dropped (171-1).
///   (The `parseHTML` rules of Tiptap's Bold, Italic, Underline, Strike, Code and
///   Highlight.) Code excludes every other mark, as in the schema: marks around or inside
///   it are dropped (`EditableMarks.adding`).
/// - Text in a `pre` takes no mark: it is a code block on the web, whose text holds none,
///   and its text joins the paragraph when pasted into one.
///
/// What it turns into text, or drops:
/// - Every other element keeps its text and loses itself: links (a `javascript:` link
///   too), spans, fonts, colours, sizes, background colours, alignment, classes and
///   every attribute.
/// - Block elements the subset lacks (`div`, `blockquote`, `pre`, `h4` to `h6`, `table`,
///   `section`) end the paragraph before them, as ProseMirror's `blockTags` do. Table
///   cells are not blocks there, so a table's cells run together in one paragraph, as on
///   the web.
/// - `script`, `style`, `head`, `title`, `noscript`, `object` and `template` are dropped
///   with their content. Images, video, inputs and other leaves are dropped.
/// - A `br` that is the last thing in a block is dropped, as ProseMirror's paste drops it.
///
/// Whitespace, when `preserveWhitespace` is false (HTML from a page): each run of ASCII
/// whitespace becomes one space; a space at the start of a block, after a hard break or
/// after another space is dropped, and so is whitespace at the end of a block. When true
/// (the web's Markdown paste), only line breaks become spaces.
enum PasteHTMLReader {
    /// ProseMirror's `blockTags`, less those the subset maps itself.
    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "canvas", "dd", "div", "dl", "fieldset",
        "figcaption", "figure", "footer", "form", "h4", "h5", "h6", "header", "hgroup", "hr",
        "noscript", "output", "pre", "section", "table", "tfoot",
    ]
    /// ProseMirror's `ignoreTags`, and `template`, whose content is never shown.
    private static let ignoredTags: Set<String> = ["head", "noscript", "object", "script", "style", "title", "template"]
    /// ProseMirror's `inlineParents`: a `br` last inside one of these is kept.
    private static let inlineParents: Set<String> = [
        "a", "abbr", "acronym", "b", "cite", "code", "del", "em", "i", "ins", "kbd", "label",
        "output", "q", "ruby", "s", "samp", "span", "strong", "sub", "sup", "time", "u", "tt", "var",
    ]

    static func slice(fromHTML html: String, preserveWhitespace: Bool) -> PasteSlice {
        readableSlice(fromHTML: html, preserveWhitespace: preserveWhitespace) ?? PasteSlice(blocks: [])
    }

    /// Nil when SwiftSoup refuses the HTML: it will not open more than 512 nested
    /// elements. The caller then pastes the clipboard's text instead.
    static func readableSlice(fromHTML html: String, preserveWhitespace: Bool) -> PasteSlice? {
        // ProseMirror's `readHTML` drops leading `<meta>` tags; SwiftSoup puts them in the
        // head, which is never read.
        guard let document = try? SwiftSoup.parseBodyFragment(html), let body = document.body() else {
            return nil
        }
        var reader = Reader(preserveWhitespace: preserveWhitespace)
        reader.visit(children: body.getChildNodes(), marks: [])
        reader.closeBlock()
        return PasteSlice(blocks: reader.blocks)
    }

    private struct Reader {
        let preserveWhitespace: Bool
        var blocks: [PasteSlice.Block] = []
        /// The textblock content is going into, if one is open.
        var open: PasteSlice.Block?
        /// The kind the next implicit textblock takes: a paragraph, or the list item an
        /// `li` is waiting to fill.
        var pendingItem: EditorBlockKind?
        /// The item the walk is inside, once its first paragraph is read: a paragraph
        /// after that is a block inside the item (171-4).
        var currentItem: EditorBlockKind?
        /// The lists the walk is inside, innermost last, with their slice numbers.
        var lists: [(kind: EditorListKind, number: Int)] = []
        var listCount = 0
        /// The quotes the walk is inside, outermost first (171-3).
        var quotes: [Int] = []

        /// How deep the walk is. Pasted HTML nests up to SwiftSoup's 512 elements; the
        /// walk is recursive and ran a test thread's stack out at about 180 levels. Past
        /// `maxDepth` the rest is read as plain text, so a paste never runs the stack out.
        /// Real pages and documents nest far less.
        var depth = 0
        static let maxDepth = 48
        /// False inside a `pre`, whose text takes no mark.
        var marksAllowed = true

        mutating func visit(children: [Node], marks: EditableMarks) {
            guard depth < Self.maxDepth else {
                for node in children {
                    if let text = node as? TextNode {
                        addText(text.getWholeText(), marks: marks)
                    } else if let element = node as? Element, !PasteHTMLReader.ignoredTags.contains(element.tagName().lowercased()) {
                        addText((try? element.text()) ?? "", marks: marks)
                    }
                }
                return
            }
            depth += 1
            defer { depth -= 1 }
            // The last child that is not empty text, found once: checking the rest of the
            // list for every child was quadratic in the number of siblings.
            let lastMeaningful = children.lastIndex { !(($0 as? TextNode)?.getWholeText().isEmpty ?? false) } ?? -1
            for (index, node) in children.enumerated() {
                if let text = node as? TextNode {
                    addText(text.getWholeText(), marks: marks)
                } else if let element = node as? Element {
                    visit(element, marks: marks, isLast: index >= lastMeaningful)
                }
            }
        }

        mutating func visit(_ element: Element, marks: EditableMarks, isLast: Bool) {
            let tag = element.tagName().lowercased()
            if Self.isIgnored(tag) { return }
            switch tag {
            case "br":
                let parent = element.parent()?.tagName().lowercased() ?? ""
                if isLast, !PasteHTMLReader.inlineParents.contains(parent) { return }
                ensureBlock()
                open?.inlines.append(.hardBreak(marks))
                return
            case "p":
                closeBlock()
                // A second paragraph inside a list item is a block inside it (171-4).
                let kind = pendingItem ?? currentItem.flatMap { $0.listPath.map { .inItem(levels: $0.levels, leaf: .paragraph) } } ?? .paragraph
                pendingItem = nil
                open = PasteSlice.Block(kind: kind, inlines: [], align: Self.alignment(element))
                visit(children: element.getChildNodes(), marks: styled(element, marks))
                closeBlock()
                return
            case "h1", "h2", "h3":
                closeBlock()
                let level = HeadingLevel(rawValue: Int(String(tag.last!))!)!
                // Inside a list item a heading is a paragraph of the item on the web; after
                // the item's first paragraph it is a heading inside the item (171-4).
                let kind = pendingItem ?? inItem(.heading(level)) ?? .heading(level)
                pendingItem = nil
                open = PasteSlice.Block(kind: kind, inlines: [], align: Self.alignment(element))
                visit(children: element.getChildNodes(), marks: styled(element, marks))
                closeBlock()
                return
            case "ul", "ol":
                closeBlock()
                pendingItem = nil
                listCount += 1
                let kind: EditorListKind = tag == "ol" ? .ordered : (element.dataType == "taskList" ? .task : .bullet)
                lists.append((kind, listCount))
                visit(children: element.getChildNodes(), marks: styled(element, marks))
                closeBlock()
                pendingItem = nil
                lists.removeLast()
                return
            case "blockquote" where lists.isEmpty || inItem(.paragraph) != nil:
                // A quote, kept with what is in it (171-3). After a list item's first
                // paragraph it stays inside the item (171-4); as an item's first block it
                // ends a paragraph only.
                closeBlock()
                pendingItem = nil
                listCount += 1
                quotes.append(listCount)
                visit(children: element.getChildNodes(), marks: styled(element, marks))
                closeBlock()
                quotes.removeLast()
                return
            case "hr" where lists.isEmpty || inItem(.horizontalRule) != nil:
                closeBlock()
                pendingItem = nil
                blocks.append(PasteSlice.Block(kind: inItem(.horizontalRule) ?? .horizontalRule, inlines: [], quotes: quotes))
                return
            case "pre" where lists.isEmpty || inItem(.paragraph) != nil:
                // A code block: its text with every line break and space kept, and no
                // mark (CodeBlock's `preserveWhitespace: 'full'`).
                closeBlock()
                pendingItem = nil
                listCount += 1
                let text = EditorEngine.codeLineBreaks(Self.codeText(element))
                let kind = inItem(.codeBlock(listCount)) ?? .codeBlock(listCount)
                blocks.append(PasteSlice.Block(kind: kind, inlines: text.isEmpty ? [] : [.text(text, [])], quotes: quotes))
                return
            case "li":
                closeBlock()
                if lists.isEmpty {
                    // A bare `li`: ProseMirror's `readHTML` wraps it in a `ul`.
                    listCount += 1
                    lists.append((.bullet, listCount))
                    visitItem(element, marks: marks)
                    lists.removeLast()
                } else {
                    visitItem(element, marks: marks)
                }
                return
            case "img", "input", "video", "audio", "iframe", "embed", "svg", "canvas", "picture",
                 "source", "track", "meta", "link", "base", "select", "textarea", "button", "wbr":
                return
            default:
                break
            }
            let inner = styled(element, marks)
            if PasteHTMLReader.blockTags.contains(tag) {
                closeBlock()
                let keepsWhitespace = tag == "pre"
                if keepsWhitespace {
                    var pre = Reader(preserveWhitespace: true, blocks: [], open: nil, pendingItem: pendingItem, lists: lists, listCount: listCount, quotes: quotes, marksAllowed: false)
                    pre.visit(children: element.getChildNodes(), marks: [])
                    pre.closeBlock()
                    blocks.append(contentsOf: pre.blocks)
                    listCount = pre.listCount
                    pendingItem = nil
                } else {
                    visit(children: element.getChildNodes(), marks: inner)
                }
                closeBlock()
                return
            }
            visit(children: element.getChildNodes(), marks: inner)
        }

        mutating func visitItem(_ element: Element, marks: EditableMarks) {
            guard let list = lists.last else { return }
            if list.kind == .task {
                let checked = (try? element.attr("data-checked")).map { $0 == "" || $0 == "true" } ?? false
                pendingItem = .taskItem(list: list.number, checked: element.hasAttr("data-checked") && checked)
            } else {
                pendingItem = list.kind.item(list: list.number)
            }
            let before = blocks.count
            let outerItem = currentItem
            currentItem = pendingItem
            defer { currentItem = outerItem }
            visit(children: element.getChildNodes(), marks: styled(element, marks))
            if pendingItem != nil, blocks.count == before, open == nil {
                // An empty item is still an item.
                blocks.append(PasteSlice.Block(kind: pendingItem!, inlines: []))
            }
            closeBlock()
            pendingItem = nil
        }

        static func isIgnored(_ tag: String) -> Bool { PasteHTMLReader.ignoredTags.contains(tag) }

        /// The text of a `pre`, a `br` as a line break, nested elements read through.
        static func codeText(_ element: Element, depth: Int = 0) -> String {
            var text = ""
            for node in element.getChildNodes() {
                if let textNode = node as? TextNode {
                    text += textNode.getWholeText()
                } else if let child = node as? Element {
                    let tag = child.tagName().lowercased()
                    if isIgnored(tag) { continue }
                    if tag == "br" {
                        text += "\n"
                    } else if depth < maxDepth {
                        text += codeText(child, depth: depth + 1)
                    } else {
                        text += (try? child.text()) ?? ""
                    }
                }
            }
            return text
        }

        // MARK: Text

        /// `leaf` as a block inside the item the walk is in, once that item's first
        /// paragraph is read (171-4). Nil outside an item, and for its first block.
        func inItem(_ leaf: EditorBlockKind) -> EditorBlockKind? {
            guard pendingItem == nil, let levels = currentItem?.listPath?.levels else { return nil }
            return .inItem(levels: levels, leaf: leaf)
        }

        mutating func ensureBlock() {
            guard open == nil else { return }
            // Text after an item's first block (loose, or in a `div`) is a paragraph of
            // the item (171-4).
            open = PasteSlice.Block(kind: pendingItem ?? inItem(.paragraph) ?? .paragraph, inlines: [])
            pendingItem = nil
        }

        mutating func addText(_ raw: String, marks: EditableMarks) {
            var text: String
            if preserveWhitespace {
                text = raw.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            } else {
                text = Self.collapse(raw)
            }
            if open == nil {
                // Whitespace between blocks is not content.
                if Self.isASCIIWhitespaceOnly(raw) { return }
                ensureBlock()
            }
            if !preserveWhitespace, text.utf16.first == 0x20 {
                let dropsLeading: Bool
                switch open?.inlines.last {
                case nil, .hardBreak?: dropsLeading = true
                case .text(let previous, _)?: dropsLeading = previous.utf16.last.map(Self.isASCIIWhitespace) ?? true
                }
                if dropsLeading { text = String(text.unicodeScalars.dropFirst()) }
            }
            guard !text.isEmpty else { return }
            open?.inlines.append(.text(text, marks))
        }

        mutating func closeBlock() {
            guard var block = open else { return }
            open = nil
            if !preserveWhitespace, case .text(let text, let marks)? = block.inlines.last {
                var scalars = Array(text.unicodeScalars)
                while let last = scalars.last, last.value < 0x80, Self.isASCIIWhitespace(UInt16(last.value)) { scalars.removeLast() }
                block.inlines.removeLast()
                if !scalars.isEmpty {
                    var trimmed = String.UnicodeScalarView()
                    trimmed.append(contentsOf: scalars)
                    block.inlines.append(.text(String(trimmed), marks))
                }
            }
            block.inlines = NoteHTMLSerializer.normalized(block.inlines)
            block.quotes = quotes
            blocks.append(block)
        }

        /// ProseMirror's `[ \t\r\n\u000c]+` to one space.
        static func collapse(_ text: String) -> String {
            var result = String.UnicodeScalarView()
            var inRun = false
            for scalar in text.unicodeScalars {
                if scalar.value < 0x80, isASCIIWhitespace(UInt16(scalar.value)) {
                    if !inRun { result.append(" ") }
                    inRun = true
                } else {
                    result.append(scalar)
                    inRun = false
                }
            }
            return String(result)
        }

        static func isASCIIWhitespace(_ unit: UInt16) -> Bool {
            unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x0C
        }

        static func isASCIIWhitespaceOnly(_ text: String) -> Bool {
            text.utf16.allSatisfy(isASCIIWhitespace)
        }

        // MARK: Marks

        /// The marks inside an element: its style first (which can clear an inherited
        /// mark), then its tag's mark, in the order ProseMirror reads them.
        func styled(_ element: Element, _ marks: EditableMarks) -> EditableMarks {
            guard marksAllowed else { return [] }
            var marks = marks
            let style = Self.declarations(element)
            if let weight = style["font-weight"] {
                if weight == "400" {
                    marks.remove(.bold)
                } else if weight.wholeMatch(of: /bold(er)?|[5-9]\d{2,}/) != nil {
                    marks = marks.adding(.bold)
                }
            }
            if let fontStyle = style["font-style"] {
                if fontStyle == "normal" {
                    marks.remove(.italic)
                } else if fontStyle == "italic" {
                    marks = marks.adding(.italic)
                }
            }
            // Strike's rule comes before Underline's in the schema's style rules; with no
            // clearing rule the order changes nothing.
            if let decoration = style["text-decoration"] {
                if decoration.contains("line-through") { marks = marks.adding(.strike) }
                if decoration.contains("underline") { marks = marks.adding(.underline) }
            }
            switch element.tagName().lowercased() {
            case "strong": marks = marks.adding(.bold)
            case "b": if style["font-weight"] != "normal" { marks = marks.adding(.bold) }
            case "em": marks = marks.adding(.italic)
            case "i": if style["font-style"] != "normal" { marks = marks.adding(.italic) }
            case "u": marks = marks.adding(.underline)
            case "s", "del", "strike": marks = marks.adding(.strike)
            case "code": marks = marks.adding(.code)
            case "mark": marks = marks.adding(.highlight)
            case "a":
                // Tiptap's `a[href]` rule keeps a link whose target `isAllowedUri` passes;
                // the web's sanitizer trims it on save. iOS also needs its gate to keep it,
                // or the note would open read-only after the paste (171-2).
                if element.hasAttr("href"), let raw = try? element.attr("href"), !raw.isEmpty, LinkHref.tiptapAllows(raw) {
                    let href = LinkHref.javaScriptTrimmed(raw)
                    if LinkHref.isKeptByWeb(href) { marks = marks.adding(.link(href)) }
                }
            default: break
            }
            return marks
        }

        /// A paragraph's or heading's alignment as Tiptap's TextAlign reads it
        /// (`element.style.textAlign`, kept only when it is one of the four values as
        /// written): the last `text-align` declaration, its value in lower case (171-4).
        static func alignment(_ element: Element) -> TextAlign? {
            guard let style = try? element.attr("style"), !style.isEmpty else { return nil }
            var found: TextAlign?
            for declaration in style.split(separator: ";") {
                guard let colon = declaration.firstIndex(of: ":"),
                      declaration[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "text-align" else { continue }
                found = TextAlign(rawValue: declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            }
            return found
        }

        /// An element's inline style as lowercase property to value, as a browser reads it.
        static func declarations(_ element: Element) -> [String: String] {
            guard let style = try? element.attr("style"), !style.isEmpty else { return [:] }
            var result: [String: String] = [:]
            for declaration in style.split(separator: ";") {
                guard let colon = declaration.firstIndex(of: ":") else { continue }
                let name = declaration[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                var value = declaration[declaration.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
                if value.hasSuffix("!important") { value = String(value.dropLast(10)).trimmingCharacters(in: .whitespaces) }
                result[name] = value
            }
            return result
        }
    }
}

private extension Element {
    var dataType: String? { hasAttr("data-type") ? try? attr("data-type") : nil }
}
