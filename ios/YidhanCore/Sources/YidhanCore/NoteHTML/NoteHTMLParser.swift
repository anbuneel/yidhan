import SwiftSoup

/// Parses a note's stored HTML into `NoteDocument`.
///
/// The input is decrypted stored HTML, which the web sanitized before encrypting. The
/// parser still treats it as untrusted: it never fetches, never runs anything, and never
/// turns markup into text. Its rules mirror the web's:
///
/// - Elements the web sanitizer removes along with their content (`script`, `style`,
///   `iframe` and the like) are dropped whole.
/// - Any other unknown element keeps its content, as DOMPurify's `KEEP_CONTENT` does.
/// - Only attributes the sanitizer allows reach the model.
/// - Whitespace-only text between blocks is dropped, as ProseMirror's parser drops it.
///   `getHTML()` never writes any.
public enum NoteHTMLParser {
    /// `ALLOWED_ATTR` in src/utils/sanitize.ts.
    public static let allowedAttributes: Set<String> = [
        "href", "target", "rel", "style", "data-type", "data-checked", "type", "checked", "disabled",
    ]

    /// Elements dropped with everything inside them. Their content is code, media or
    /// form state, never words the writer typed.
    static let droppedElements: Set<String> = [
        "script", "style", "iframe", "frame", "frameset", "object", "embed", "applet",
        "template", "noscript", "noembed", "noframes", "svg", "math", "canvas", "video",
        "audio", "picture", "source", "track", "img", "image", "meta", "link", "base",
        "head", "title", "select", "textarea", "option", "datalist",
    ]

    /// Elements that sit inside a line of text. In a block container they join the
    /// current run of inline content; everything else there starts a block.
    static let inlineElements: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "br", "cite", "code", "data", "del", "dfn", "em",
        "font", "i", "input", "ins", "kbd", "label", "mark", "q", "s", "samp", "small",
        "span", "strike", "strong", "sub", "sup", "time", "u", "var", "wbr", "button",
    ]

    /// Parses `html`. Throws only if SwiftSoup itself fails.
    public static func parse(_ html: String) throws -> NoteDocument {
        let document = try SwiftSoup.parseBodyFragment(html)
        guard let body = document.body() else { return NoteDocument(blocks: []) }
        return NoteDocument(blocks: blocks(in: body.getChildNodes()))
    }

    // MARK: Blocks

    private static func blocks(in nodes: [Node]) -> [NoteBlock] {
        var result: [NoteBlock] = []
        var run: [Node] = []

        func flushRun() {
            defer { run.removeAll() }
            let isBlank = run.allSatisfy { node in
                (node as? TextNode).map { $0.getWholeText().trimmingASCIIWhitespace().isEmpty } ?? false
            }
            if isBlank { return }
            let content = inlines(in: run)
            if !content.isEmpty { result.append(.looseInline(content)) }
        }

        for node in nodes {
            if let element = node as? Element {
                let tag = element.tagName().lowercased()
                if droppedElements.contains(tag) { continue }
                if inlineElements.contains(tag) && !containsBlock(element) {
                    run.append(node)
                } else if inlineElements.contains(tag) {
                    // Malformed HTML can leave a block inside an inline element, such as an
                    // <h2> inside an unclosed <strong>. Keep the element as a container so
                    // its blocks stay blocks.
                    flushRun()
                    result.append(.container(Container(
                        tag: tag, attributes: allowedAttributes(of: element), blocks: blocks(in: element.getChildNodes())
                    )))
                } else {
                    flushRun()
                    result.append(contentsOf: block(for: element, tag: tag))
                }
            } else if node is TextNode {
                run.append(node)
            }
            // Comments, data nodes and doctype nodes carry nothing to show.
        }
        flushRun()
        return result
    }

    /// True if any descendant is a block element that is kept.
    private static func containsBlock(_ element: Element) -> Bool {
        for child in element.getChildNodes() {
            guard let child = child as? Element else { continue }
            let tag = child.tagName().lowercased()
            if droppedElements.contains(tag) { continue }
            if !inlineElements.contains(tag) || containsBlock(child) { return true }
        }
        return false
    }

    private static func block(for element: Element, tag: String) -> [NoteBlock] {
        let attributes = allowedAttributes(of: element)
        switch tag {
        case "p":
            return [.paragraph(Paragraph(attributes: attributes, content: inlines(in: element.getChildNodes())))]
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(String(tag.dropFirst()))!
            return [.heading(Heading(level: level, attributes: attributes, content: inlines(in: element.getChildNodes())))]
        case "blockquote":
            return [.blockquote(Blockquote(attributes: attributes, blocks: blocks(in: element.getChildNodes())))]
        case "pre":
            return [.codeBlock(codeBlock(for: element, attributes: attributes))]
        case "hr":
            return [.horizontalRule(attributes: attributes)]
        case "ul" where attributes.value(of: "data-type") == "taskList":
            return [.taskList(TaskList(attributes: attributes, items: taskItems(in: element)))]
        case "ul":
            return [.bulletList(NoteList(attributes: attributes, items: listItems(in: element)))]
        case "ol":
            return [.orderedList(NoteList(attributes: attributes, items: listItems(in: element)))]
        default:
            return [.container(Container(tag: tag, attributes: attributes, blocks: blocks(in: element.getChildNodes())))]
        }
    }

    private static func codeBlock(for pre: Element, attributes: [HTMLAttribute]) -> CodeBlock {
        let elementChildren = pre.getChildNodes().compactMap { $0 as? Element }
        let onlyChild = pre.getChildNodes().count == 1 ? elementChildren.first : nil
        if let code = onlyChild, code.tagName().lowercased() == "code" {
            return CodeBlock(
                preAttributes: attributes,
                codeAttributes: allowedAttributes(of: code),
                text: literalText(of: code)
            )
        }
        return CodeBlock(preAttributes: attributes, codeAttributes: nil, text: literalText(of: pre))
    }

    /// Every descendant's text, in order, exactly as stored. A `<br>` counts as a newline.
    private static func literalText(of node: Node) -> String {
        var text = ""
        for child in node.getChildNodes() {
            if let textNode = child as? TextNode {
                text += textNode.getWholeText()
            } else if let element = child as? Element {
                let tag = element.tagName().lowercased()
                if droppedElements.contains(tag) { continue }
                text += tag == "br" ? "\n" : literalText(of: element)
            }
        }
        return text
    }

    private static func listItems(in list: Element) -> [ListItem] {
        groupItems(in: list).map { item in
            switch item {
            case .element(let li):
                return ListItem(attributes: allowedAttributes(of: li), blocks: blocks(in: li.getChildNodes()))
            case .stray(let nodes):
                return ListItem(attributes: [], blocks: blocks(in: nodes))
            }
        }
    }

    private static func taskItems(in list: Element) -> [TaskItem] {
        groupItems(in: list).map { item in
            switch item {
            case .stray(let nodes):
                return TaskItem(attributes: [], checkboxAttributes: nil, blocks: blocks(in: nodes))
            case .element(let li):
                let children = li.getChildNodes()
                let label = children.lazy.compactMap { $0 as? Element }.first { $0.tagName().lowercased() == "label" }
                let checkbox = label?.getChildNodes().lazy.compactMap { $0 as? Element }
                    .first { $0.tagName().lowercased() == "input" }
                // Tiptap reads the content from the item's first <div>, or the item itself.
                let contentNodes: [Node]
                if let div = firstDescendant(of: li, tag: "div") {
                    contentNodes = div.getChildNodes()
                } else {
                    contentNodes = children.filter { $0 !== label }
                }
                return TaskItem(
                    attributes: allowedAttributes(of: li),
                    checkboxAttributes: checkbox.map(allowedAttributes(of:)),
                    blocks: blocks(in: contentNodes)
                )
            }
        }
    }

    private enum ItemNodes {
        case element(Element)
        /// Content that sat in the list outside any `<li>`. Kept as an item of its own so
        /// its text is not lost.
        case stray([Node])
    }

    private static func groupItems(in list: Element) -> [ItemNodes] {
        var result: [ItemNodes] = []
        var stray: [Node] = []
        func flushStray() {
            let isBlank = stray.allSatisfy { node in
                (node as? TextNode).map { $0.getWholeText().trimmingASCIIWhitespace().isEmpty } ?? !(node is Element)
            }
            if !isBlank { result.append(.stray(stray)) }
            stray.removeAll()
        }
        for node in list.getChildNodes() {
            if let element = node as? Element, element.tagName().lowercased() == "li" {
                flushStray()
                result.append(.element(element))
            } else {
                stray.append(node)
            }
        }
        flushStray()
        return result
    }

    private static func firstDescendant(of element: Element, tag: String) -> Element? {
        for child in element.getChildNodes() {
            guard let child = child as? Element else { continue }
            if child.tagName().lowercased() == tag { return child }
            if let found = firstDescendant(of: child, tag: tag) { return found }
        }
        return nil
    }

    // MARK: Inlines

    private static func inlines(in nodes: [Node]) -> [NoteInline] {
        var result: [NoteInline] = []
        for node in nodes {
            if let textNode = node as? TextNode {
                let text = textNode.getWholeText()
                if !text.isEmpty { result.append(.text(text)) }
            } else if let element = node as? Element {
                let tag = element.tagName().lowercased()
                if droppedElements.contains(tag) { continue }
                let attributes = allowedAttributes(of: element)
                if tag == "br" {
                    result.append(.hardBreak(attributes: attributes))
                } else {
                    let mark = InlineMark(kind: markKind(for: tag), tag: tag, attributes: attributes)
                    result.append(.element(InlineElement(mark: mark, content: inlines(in: element.getChildNodes()))))
                }
            }
        }
        return result
    }

    private static func markKind(for tag: String) -> InlineMark.Kind {
        switch tag {
        case "strong", "b": .bold
        case "em", "i": .italic
        case "u": .underline
        case "s", "strike", "del": .strike
        case "code": .code
        case "mark": .highlight
        case "a": .link
        default: .other
        }
    }

    private static func allowedAttributes(of element: Element) -> [HTMLAttribute] {
        guard let attributes = element.getAttributes() else { return [] }
        return attributes.asList().compactMap { attribute in
            let name = attribute.getKey().lowercased()
            guard allowedAttributes.contains(name) else { return nil }
            return HTMLAttribute(name: name, value: attribute.getValue())
        }
    }
}
