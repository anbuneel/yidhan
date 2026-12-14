import SwiftUI
import UIKit
import YidhanCore

/// Visual attributes for the editor's text storage, derived from the semantic ones
/// (`.yidhanBlock`, `.yidhanMarks`). Never read back into the model.
///
/// Faces, sizes, colours, line heights and block gaps are the reader's
/// (`ReadingFonts`, `NoteTextStyle`, `BlockMargins`, `ListMetrics`), so a note looks
/// the same read and edited. Everything scales with Dynamic Type for `traits`.
@MainActor
struct EditorStyle {
    let traits: UITraitCollection

    /// 1em of note text, scaled: the reader's `@ScaledMetric(relativeTo: .body) em = 17`.
    var em: CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traits) }

    static let textNote = uiColor(Theme.textNote)
    static let textPrimary = uiColor(Theme.textPrimary)

    static func uiColor(_ color: Color) -> UIColor {
        UIColor { traits in UIColor(color).resolvedColor(with: traits) }
    }

    static func textStyle(for kind: EditorBlockKind) -> NoteTextStyle {
        switch kind {
        case .heading(let level): .heading(level: level.rawValue)
        case .paragraph, .bulletItem, .orderedItem: .body
        }
    }

    func font(for kind: EditorBlockKind, marks: EditableMarks) -> UIFont {
        ReadingFonts.uiFont(Self.textStyle(for: kind).role, bold: marks.contains(.bold), italic: marks.contains(.italic), traits: traits)
    }

    func color(for kind: EditorBlockKind) -> UIColor {
        if case .heading = kind { return Self.textPrimary }
        return Self.textNote
    }

    /// Line spacing in points: the reader's `NoteTextStyle.lineSpacing`, scaled.
    func lineSpacing(for kind: EditorBlockKind) -> CGFloat {
        Self.textStyle(for: kind).lineSpacing * em / 17
    }

    /// The space above a paragraph, as the reader spaces blocks: 1em between top-level
    /// blocks, or a larger margin that collapses with it; list items sit `itemGap` plus
    /// a line's spacing apart. TextKit already adds the previous paragraph's line
    /// spacing under its last line, so that is taken off.
    func spacingBefore(_ kind: EditorBlockKind, after previous: EditorBlockKind?) -> CGFloat {
        guard let previous else { return 0 }
        let gap: CGFloat
        if previous.isListItem, previous == kind {
            gap = ListMetrics.itemGap * em + lineSpacing(for: kind)
        } else {
            gap = max(1, Self.bottomMargin(previous), Self.topMargin(kind)) * em
        }
        return max(0, gap - lineSpacing(for: previous))
    }

    /// `BlockMargins.top`, for the editor's kinds.
    static func topMargin(_ kind: EditorBlockKind) -> CGFloat {
        switch kind {
        case .heading(.one): 32 / 19.2
        case .heading(.two): 28 / 19.2
        case .heading(.three): 24 / 19.2
        case .bulletItem, .orderedItem: 12 / 19.2
        case .paragraph: 0
        }
    }

    /// `BlockMargins.bottom`, for the editor's kinds.
    static func bottomMargin(_ kind: EditorBlockKind) -> CGFloat {
        switch kind {
        case .heading: 8 / 19.2
        case .bulletItem, .orderedItem: 12 / 19.2
        case .paragraph: 0
        }
    }

    /// Where an item's text starts: the reader's marker column, as wide as the widest
    /// marker in the list plus its gap, and never narrower than the web's indent.
    func listIndent(kind: EditorBlockKind, itemCount: Int) -> CGFloat {
        let label: String
        switch kind {
        case .orderedItem: label = "\(max(itemCount, 1))."
        default: label = "\u{2022}"
        }
        let markerFont = font(for: kind, marks: [])
        let width = (label as NSString).size(withAttributes: [.font: markerFont]).width
        return max(ListMetrics.indent(em: em), ceil(width) + ListMetrics.markerGap(em: em))
    }

    func paragraphStyle(
        for kind: EditorBlockKind,
        after previous: EditorBlockKind?,
        textList: NSTextList?,
        listIndent: CGFloat
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing(for: kind)
        style.paragraphSpacingBefore = spacingBefore(kind, after: previous)
        if let textList {
            style.textLists = [textList]
            style.headIndent = listIndent
            style.firstLineHeadIndent = listIndent
            // The marker ends a gap before the text, right-aligned, as the reader's
            // marker column is.
            style.tabStops = [
                NSTextTab(textAlignment: .right, location: listIndent - ListMetrics.markerGap(em: em)),
                NSTextTab(textAlignment: .natural, location: listIndent),
            ]
            style.defaultTabInterval = listIndent
        }
        return style
    }
}
