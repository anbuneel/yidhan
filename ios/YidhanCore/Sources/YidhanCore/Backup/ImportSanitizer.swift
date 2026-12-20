import Foundation
import SwiftSoup

/// `sanitizeHtml` in `src/utils/sanitize.ts`, for note bodies a restore brings in.
///
/// The web runs every imported body through DOMPurify with an allowlist and one hook.
/// This applies the same rules to the same parse tree (SwiftSoup is an HTML5 parser) and
/// writes the result the way a browser serializes `innerHTML`:
///
/// - Allowed elements stay with their allowed attributes. Any other element is removed
///   and its content kept, except the elements whose content DOMPurify drops too
///   (`script`, `style`, `iframe`, `svg`, `math`, `template` and the rest of
///   `DEFAULT_FORBID_CONTENTS`). Comments go.
/// - An attribute stays only if DOMPurify keeps it: on the allowlist, or any `data-*`
///   or `aria-*` name, never an `on…` handler. A value is trimmed, and refused if it could
///   break out of markup (`-->`, `</style`, `/>`). Every allowed attribute but `style`
///   must also pass DOMPurify's URI check, so `href="javascript:…"` goes.
/// - The hook: `class` goes; `style` stays only as `text-align` on `p`, `h1` to `h3` and
///   `blockquote`; a link with `target="_blank"` gets `rel="noopener noreferrer"`; an
///   `input` stays only as a disabled checkbox.
///
/// `web-backup-restore.json` holds the web's output for a set of inputs, and the Swift
/// test checks this gives the same text.
public enum ImportSanitizer {
    /// `ALLOWED_TAGS`.
    static let allowedTags: Set<String> = [
        "p", "br", "strong", "em", "u", "s", "code", "pre", "mark",
        "h1", "h2", "h3", "h4", "h5", "h6",
        "ul", "ol", "li", "label", "input",
        "blockquote", "hr",
        "a",
        "span", "div",
    ]

    /// `ALLOWED_ATTR`, with `target` from `ADD_ATTR`.
    static let allowedAttributes: Set<String> = [
        "href", "target", "rel", "style", "data-type", "data-checked", "type", "checked", "disabled",
    ]

    /// `FORBID_ATTR`.
    static let forbiddenAttributes: Set<String> = ["onerror", "onload", "onclick", "onmouseover"]

    /// DOMPurify's `DEFAULT_FORBID_CONTENTS` (3.5): removed with everything inside.
    /// `noscript` is on that list, but the web keeps its content: DOMParser parses with
    /// scripting off, and DOMPurify then removes only the element. Matched here.
    static let droppedWithContent: Set<String> = [
        "annotation-xml", "audio", "colgroup", "desc", "foreignobject", "head", "iframe",
        "math", "mi", "mn", "mo", "ms", "mtext", "noembed", "noframes", "plaintext",
        "script", "selectedcontent", "style", "svg", "template", "thead", "title", "video", "xmp",
    ]

    /// `URI_SAFE_ATTRIBUTES` that are also allowed here: their value is not checked.
    static let uriSafeAttributes: Set<String> = ["style"]

    static let voidElements: Set<String> = [
        "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img",
        "input", "keygen", "link", "meta", "param", "source", "track", "wbr",
    ]

    static let textAlignTags: Set<String> = ["p", "h1", "h2", "h3", "blockquote"]

    /// The sanitized HTML. Throws only if SwiftSoup cannot parse at all.
    public static func sanitize(_ html: String) throws -> String {
        // DOMPurify returns a string with no `<` as it is, unparsed.
        guard html.utf8.contains(0x3C) else { return html }
        // The HTML parser's input preprocessing: CR LF and lone CR become LF.
        let html = html.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        // DOMPurify 3.5.1 parses the input as a whole document and reads the body. A body
        // fragment gives the same tree for ordinary body content. Content a browser would
        // hoist into the head, a leading comment or a stray end tag can come out with a
        // little more kept or a differently nested tree; nothing unsafe, since the output
        // is rebuilt from allowed tags and escaped text only.
        let document = try SwiftSoup.parseBodyFragment(html)
        guard let body = document.body() else { return "" }
        var out = ""
        out.reserveCapacity(html.utf8.count)
        emit(body.getChildNodes(), into: &out)
        return out
    }

    private static func emit(_ nodes: [Node], into out: inout String) {
        for node in nodes {
            if let text = node as? TextNode {
                appendText(text.getWholeText(), to: &out)
            } else if let element = node as? Element {
                emit(element, into: &out)
            }
            // Comments, data nodes (script and style text), doctypes: nothing.
        }
    }

    private static func emit(_ element: Element, into out: inout String) {
        let tag = element.tagName().lowercased()
        if droppedWithContent.contains(tag) { return }
        guard allowedTags.contains(tag) else {
            // KEEP_CONTENT: the element goes, its children take its place.
            emit(element.getChildNodes(), into: &out)
            return
        }
        guard let attributes = sanitizedAttributes(of: element, tag: tag) else { return }
        out += "<\(tag)"
        for (name, value) in attributes {
            out += " \(name)=\""
            appendAttribute(value, to: &out)
            out += "\""
        }
        out += ">"
        if voidElements.contains(tag) { return }
        emit(element.getChildNodes(), into: &out)
        out += "</\(tag)>"
    }

    /// `_sanitizeAttributes`, then the hook. Nil when the hook removes the element.
    static func sanitizedAttributes(of element: Element, tag: String) -> [(String, String)]? {
        var kept: [(String, String)] = []
        for attribute in element.getAttributes()?.asList() ?? [] {
            let name = attribute.getKey().lowercased()
            let raw = attribute.getValue()
            let value = name == "value" ? raw : NoteValidation.ecmaScriptTrim(raw)
            guard !breaksOut(value), !value.contains("/>") else { continue }
            guard isValidAttribute(tag: tag, name: name, value: value) else { continue }
            kept.append((name, value))
        }

        func index(_ name: String) -> Int? { kept.firstIndex { $0.0 == name } }
        func set(_ name: String, _ value: String) {
            if let at = index(name) { kept[at].1 = value } else { kept.append((name, value)) }
        }
        func remove(_ name: String) { kept.removeAll { $0.0 == name } }

        remove("class")
        if let at = index("style") {
            if let align = textAlign(kept[at].1), textAlignTags.contains(tag) {
                kept[at].1 = "text-align: \(align);"
            } else {
                kept.remove(at: at)
            }
        }
        if tag == "a", let at = index("target"), kept[at].1 == "_blank" {
            set("rel", "noopener noreferrer")
        }
        if tag == "input" {
            guard let at = index("type"), kept[at].1.lowercased() == "checkbox" else { return nil }
            kept[at].1 = "checkbox"
            set("disabled", "")
            if index("checked") != nil { set("checked", "") }
        }
        return kept
    }

    /// `_isValidAttribute` for this configuration.
    static func isValidAttribute(tag: String, name: String, value: String) -> Bool {
        if forbiddenAttributes.contains(name) { return false }
        if name == "patchsrc" || (name == "for" && tag != "label" && tag != "output") { return false }
        if isDataAttribute(name) || isAriaAttribute(name) { return true }
        guard allowedAttributes.contains(name) else { return false }
        if uriSafeAttributes.contains(name) { return true }
        if isAllowedURI(compact(value)) { return true }
        return value.isEmpty
    }

    /// `ATTR_VALUE_BREAKOUT`: `-->`, `--!>`, `]>`, or a closing raw-text tag.
    static func breaksOut(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower.contains("-->") || lower.contains("--!>") || lower.contains("]>") { return true }
        for tag in ["style", "script", "title", "xmp", "textarea", "noscript", "iframe", "noembed", "noframes"] where lower.contains("</\(tag)") {
            return true
        }
        return false
    }

    /// `^data-[\-\w.\u00B7-\uFFFF]+$`.
    static func isDataAttribute(_ name: String) -> Bool {
        guard name.hasPrefix("data-") else { return false }
        let rest = name.utf16.dropFirst(5)
        guard !rest.isEmpty else { return false }
        return rest.allSatisfy { unit in
            isWordUnit(unit) || unit == 0x2D || unit == 0x2E || unit >= 0x00B7
        }
    }

    /// `^aria-[\-\w]+$`.
    static func isAriaAttribute(_ name: String) -> Bool {
        guard name.hasPrefix("aria-") else { return false }
        let rest = name.utf16.dropFirst(5)
        guard !rest.isEmpty else { return false }
        return rest.allSatisfy { isWordUnit($0) || $0 == 0x2D }
    }

    /// JavaScript's `\w`: `[A-Za-z0-9_]`.
    private static func isWordUnit(_ unit: UInt16) -> Bool {
        (0x30...0x39).contains(unit) || (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F
    }

    /// `ATTR_WHITESPACE` removed: U+0000 to U+0020, U+00A0, U+1680, U+180E, U+2000 to
    /// U+2029, U+205F, U+3000.
    static func compact(_ value: String) -> [UInt16] {
        value.utf16.filter { unit in
            !(unit <= 0x20 || unit == 0xA0 || unit == 0x1680 || unit == 0x180E || (0x2000...0x2029).contains(unit) || unit == 0x205F || unit == 0x3000)
        }
    }

    /// `IS_ALLOWED_URI`, case-insensitive:
    /// `^(?:(?:(?:f|ht)tps?|mailto|tel|callto|sms|cid|xmpp|matrix):|[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|$))`.
    static func isAllowedURI(_ units: [UInt16]) -> Bool {
        guard !units.isEmpty else { return false }
        let lower = units.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
        let text = String(decoding: lower, as: UTF16.self)
        for scheme in ["ftp:", "ftps:", "http:", "https:", "mailto:", "tel:", "callto:", "sms:", "cid:", "xmpp:", "matrix:"] where text.hasPrefix(scheme) {
            return true
        }
        let firstLower = lower[0]
        if !(0x61...0x7A).contains(firstLower) { return true }
        // [a-z+.\-]+ then a character outside [a-z+.\-:], or the end. The run is greedy
        // and the class has no ':', so it backtracks to the same answer.
        func inRun(_ unit: UInt16) -> Bool { (0x61...0x7A).contains(unit) || unit == 0x2B || unit == 0x2E || unit == 0x2D }
        var index = 0
        while index < lower.count, inRun(lower[index]) { index += 1 }
        if index == lower.count { return true }
        return lower[index] != 0x3A
    }

    /// The hook's `^text-align\s*:\s*(left|right|center|justify)\s*;?$`, case-insensitive,
    /// on the trimmed style. The value lowercased, or nil.
    static func textAlign(_ style: String) -> String? {
        var rest = Substring(NoteValidation.ecmaScriptTrim(style).lowercased())
        guard rest.hasPrefix("text-align") else { return nil }
        rest = rest.dropFirst("text-align".count)
        rest = rest.drop { isRegexSpace($0) }
        guard rest.first == ":" else { return nil }
        rest = rest.dropFirst().drop { isRegexSpace($0) }
        for value in ["left", "right", "center", "justify"] where rest.hasPrefix(value) {
            var tail = rest.dropFirst(value.count).drop { isRegexSpace($0) }
            if tail.first == ";" { tail = tail.dropFirst() }
            return tail.isEmpty ? value : nil
        }
        return nil
    }

    /// JavaScript's `\s` for the characters a style can hold.
    private static func isRegexSpace(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { NoteValidation.isECMAScriptWhitespace($0) }
    }

    /// Text as `innerHTML` writes it: `&`, `<`, `>` and U+00A0 escaped.
    static func appendText(_ text: String, to out: inout String) {
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\u{A0}": out += "&nbsp;"
            default: out.unicodeScalars.append(scalar)
            }
        }
    }

    /// An attribute value as `innerHTML` writes it: `&`, `"` and U+00A0 escaped.
    static func appendAttribute(_ value: String, to out: inout String) {
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "\"": out += "&quot;"
            case "\u{A0}": out += "&nbsp;"
            default: out.unicodeScalars.append(scalar)
            }
        }
    }
}
