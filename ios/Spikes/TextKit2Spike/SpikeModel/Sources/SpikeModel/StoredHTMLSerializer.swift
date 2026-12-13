// Writes the stored form: what Tiptap's getHTML() gives after sanitizeHtml. innerHTML
// escapes & < > and U+00A0 in text and nothing else; <br> has no slash; marks open and
// close the way ProseMirror's DOMSerializer does (keep the common prefix of active marks).

public enum StoredHTMLSerializer {
    public static func serialize(_ doc: SpikeDocument) -> String {
        var out = ""
        for block in doc.blocks {
            switch block {
            case let .paragraph(content):
                out += "<p>" + inlineHTML(content) + "</p>"
            case let .heading(level, content):
                out += "<h\(level)>" + inlineHTML(content) + "</h\(level)>"
            case let .list(kind, items):
                out += "<\(kind.rawValue)>"
                for item in items {
                    out += "<li><p>" + inlineHTML(item) + "</p></li>"
                }
                out += "</\(kind.rawValue)>"
            }
        }
        return out
    }

    static func inlineHTML(_ content: [Inline]) -> String {
        var out = ""
        var active: [Mark] = []
        for inline in content {
            let marks: [Mark]
            switch inline {
            case let .text(_, m), let .hardBreak(m): marks = m
            }
            var keep = 0
            while keep < active.count, keep < marks.count, active[keep] == marks[keep] { keep += 1 }
            while active.count > keep { out += "</\(active.removeLast().tag)>" }
            for mark in marks[keep...] {
                out += "<\(mark.tag)>"
                active.append(mark)
            }
            switch inline {
            case let .text(s, _): out += escape(s)
            case .hardBreak: out += "<br>"
            }
        }
        while let mark = active.popLast() { out += "</\(mark.tag)>" }
        return out
    }

    static func escape(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            switch c {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\u{00A0}": out.append(contentsOf: "&nbsp;".unicodeScalars)
            default: out.append(c)
            }
        }
        return String(out)
    }
}
