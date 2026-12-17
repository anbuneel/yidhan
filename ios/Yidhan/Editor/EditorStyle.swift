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

    /// 1em of note text, scaled: the reader's `@ScaledMetric(relativeTo: .body) em`.
    var em: CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: ReadingFonts.bodySize, compatibleWith: traits) }

    static let textNote = uiColor(Theme.textNote)
    static let textPrimary = uiColor(Theme.textPrimary)
    /// List markers take the accent colour, as in the reader.
    static let marker = uiColor(Theme.accent)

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
        Self.textStyle(for: kind).lineSpacing * em / ReadingFonts.bodySize
    }

    /// The space above a paragraph, as the reader spaces blocks: 1em between top-level
    /// blocks, or a larger margin that collapses with it; list items sit `itemGap` plus
    /// a line's spacing apart. TextKit 2 puts a paragraph's own line spacing above its
    /// first line (measured against the reader on the simulator), so that is taken off.
    func spacingBefore(_ kind: EditorBlockKind, after previous: EditorBlockKind?) -> CGFloat {
        guard let previous else { return 0 }
        let gap: CGFloat
        if previous.isListItem, previous == kind {
            gap = ListMetrics.itemGap * em + lineSpacing(for: kind)
        } else {
            gap = max(1, Self.bottomMargin(previous), Self.topMargin(kind)) * em
        }
        return max(0, gap - lineSpacing(for: kind))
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
        max(ListMetrics.indent(em: em), markerWidth(kind: kind, itemCount: itemCount) + ListMetrics.markerGap(em: em))
    }

    /// The marker's right edge: the indent less the gap, as the reader pads it.
    func markerTrailingEdge(listIndent: CGFloat) -> CGFloat {
        listIndent - ListMetrics.markerGap(em: em)
    }

    /// The label for the item at `ordinal` (from 1). Stored HTML has no `start`, so
    /// numbers always begin at 1.
    static func markerLabel(kind: EditorBlockKind, ordinal: Int) -> String {
        if case .orderedItem = kind { return "\(ordinal)." }
        return "\u{2022}"
    }

    /// The reader's marker font (`ReadingFonts.marker`): the body face with digits of one
    /// width, so "8." and "18." line up on the right.
    func markerFont(for kind: EditorBlockKind) -> UIFont {
        let base = font(for: kind, marks: [])
        let digits: [UIFontDescriptor.FeatureKey: Int] = [.type: kNumberSpacingType, .selector: kMonospacedNumbersSelector]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: [digits]])
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    /// The width of the widest marker in a list of this length.
    func markerWidth(kind: EditorBlockKind, itemCount: Int) -> CGFloat {
        let label = Self.markerLabel(kind: kind, ordinal: max(itemCount, 1))
        return ceil((label as NSString).size(withAttributes: [.font: markerFont(for: kind)]).width)
    }

    /// A list item's text is indented by `listIndent`, on every line; the marker is
    /// drawn in that margin by `ListItemLayoutFragment`.
    func paragraphStyle(for kind: EditorBlockKind, after previous: EditorBlockKind?, listIndent: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing(for: kind)
        style.paragraphSpacingBefore = spacingBefore(kind, after: previous)
        if kind.isListItem {
            style.headIndent = listIndent
            style.firstLineHeadIndent = listIndent
        }
        return style
    }
}
