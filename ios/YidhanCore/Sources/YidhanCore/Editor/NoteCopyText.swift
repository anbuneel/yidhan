import Foundation

/// What Copy puts on the pasteboard, after a failed save or from the share menu: the
/// note's words as plain text.
///
/// The layout follows the web's `formatNoteForClipboard` (`src/utils/noteClipboard.ts`):
/// the title, or "Untitled", then a blank line, then the body. In the body, one line per
/// paragraph, heading and list item; a hard break starts a new line; a bullet item starts
/// with "• ", a numbered item with its number, "1. ", counted within its list, and a task
/// item with "[x] " or "[ ] ", as a note the editor does not open is copied.
///
/// Where it differs from the web, on purpose: the web reads the body with `textContent`,
/// which runs paragraphs together with no line break between them, and counts numbered
/// items across every list in the note. iOS keeps one line per block and numbers each
/// list from 1, so the copy reads as the note does. Tags are not included: the iOS editor
/// has none yet (172-1). Text is copied as it is in the editor, marks dropped.
public enum NoteCopyText {
    public static func text(title: String, document: EditableDocument) -> String {
        let shownTitle = title.isEmpty ? NoteTitleRule.placeholder : title
        return shownTitle + "\n\n" + body(document)
    }

    /// The same layout for a note the editor does not open, which can hold more: "[x] " and
    /// "[ ] " before a task, "> " before each line of a quote, "---" for a rule, two spaces
    /// for each list a list sits in, and code as it is stored.
    public static func text(title: String, document: NoteDocument) -> String {
        let shownTitle = title.isEmpty ? NoteTitleRule.placeholder : title
        let body = PrintedBlock.blocks(of: document).map(line).joined(separator: "\n")
        return shownTitle + "\n\n" + NoteValidation.ecmaScriptTrim(body)
    }

    private static func line(_ block: PrintedBlock) -> String {
        let marker = switch block.marker {
        case .bullet?: "• "
        case .number(let number)?: "\(number). "
        case .checkbox(let isChecked)?: isChecked ? "[x] " : "[ ] "
        case nil: ""
        }
        let indent = String(repeating: "  ", count: max(0, block.listDepth - 1))
        let words = block.kind == .rule ? "---" : block.text
        let quote = String(repeating: "> ", count: block.quoteDepth)
        return (indent + marker + words)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { quote + $0 }
            .joined(separator: "\n")
    }

    static func body(_ document: EditableDocument) -> String {
        var lines: [String] = []
        blockLines(document.blocks, into: &lines)
        return NoteValidation.ecmaScriptTrim(lines.joined(separator: "\n"))
    }

    /// Lines for blocks; a quote's lines each start with "> ", as a printed quote's do,
    /// a rule is "---" and code is copied as it is (171-3).
    private static func blockLines(_ blocks: [EditableBlock], into lines: inout [String]) {
        for block in blocks {
            switch block {
            case .paragraph(let content, _), .heading(_, let content, _):
                lines.append(line(content))
            case .bulletList(let items):
                listLines(items, kind: .bullet, depth: 1, into: &lines)
            case .orderedList(let items):
                listLines(items, kind: .ordered, depth: 1, into: &lines)
            case .taskList(let items):
                listLines(items, kind: .task, depth: 1, into: &lines)
            case .blockquote(let quoted):
                var inner: [String] = []
                blockLines(quoted, into: &inner)
                for text in inner {
                    lines.append(contentsOf: text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 })
                }
            case .codeBlock(let code):
                lines.append(code.text)
            case .horizontalRule:
                lines.append("---")
            }
        }
    }

    /// A list's items, each nested list two spaces further in, as `line(_:)` indents a
    /// printed list.
    private static func listLines(_ items: [EditableListItem], kind: EditorListKind, depth: Int, into lines: inout [String]) {
        let indent = String(repeating: "  ", count: depth - 1)
        for (index, item) in items.enumerated() {
            let marker = switch kind {
            case .bullet: "• "
            case .ordered: "\(index + 1). "
            case .task: item.checked ? "[x] " : "[ ] "
            }
            lines.append(indent + marker + line(item.content))
            // The item's other blocks (171-4): a nested list two spaces further in, the
            // rest at the item's indent with no marker, as a printed item's are.
            for block in item.blocks {
                if let (kind, items) = block.listItems {
                    listLines(items, kind: kind, depth: depth + 1, into: &lines)
                } else {
                    var inner: [String] = []
                    blockLines([block], into: &inner)
                    for text in inner {
                        lines.append(contentsOf: text.split(separator: "\n", omittingEmptySubsequences: false).map { indent + $0 })
                    }
                }
            }
        }
    }

    private static func line(_ content: [EditableInline]) -> String {
        var result = String.UnicodeScalarView()
        for inline in content {
            switch inline {
            case .text(let text, _): result.append(contentsOf: text.unicodeScalars)
            case .hardBreak: result.append("\n")
            }
        }
        return String(result)
    }
}
