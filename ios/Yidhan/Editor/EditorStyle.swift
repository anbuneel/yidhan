import SwiftUI
import UIKit
import YidhanCore

/// Visual attributes for the editor's text storage, derived from the semantic ones
/// (`.yidhanBlock`, `.yidhanMarks`, `.yidhanLink`). Never read back into the model.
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
    /// An empty task box takes the tertiary text colour, as in the reader (`TaskCheckbox`).
    static let checkbox = uiColor(Theme.textTertiary)
    static let onAccent = uiColor(Theme.onAccent)

    /// The marker labels of a task item, as `.yidhanListMarker` holds them. The box is
    /// drawn as the reader's symbol, not as these characters (`markerDrawing`).
    nonisolated static let uncheckedLabel = "\u{2610}"
    nonisolated static let checkedLabel = "\u{2611}"

    nonisolated static func isCheckbox(_ label: String) -> Bool { label == uncheckedLabel || label == checkedLabel }

    /// The text of a ticked task item, and everything nested in it, is struck through at
    /// 60% opacity, as on the web (`li[data-checked="true"] > div`).
    static let checkedOpacity: CGFloat = 0.6

    /// `color` faded once for each ticked item it is inside: the web's `opacity: 0.6`
    /// compounds, so text in a ticked item inside a ticked item is at 36%.
    static func faded(_ color: UIColor, levels: Int = 1) -> UIColor {
        guard levels > 0 else { return color }
        return faded(color, opacity: pow(checkedOpacity, CGFloat(levels)))
    }

    static func uiColor(_ color: Color) -> UIColor {
        UIColor { traits in UIColor(color).resolvedColor(with: traits) }
    }

    static func textStyle(for kind: EditorBlockKind) -> NoteTextStyle {
        switch kind {
        case .heading(let level): .heading(level: level.rawValue)
        case .paragraph, .listItem: .body
        }
    }

    func font(for kind: EditorBlockKind, marks: EditableMarks) -> UIFont {
        ReadingFonts.uiFont(
            Self.textStyle(for: kind).role,
            bold: marks.contains(.bold),
            italic: marks.contains(.italic),
            code: marks.contains(.code),
            traits: traits
        )
    }

    /// Struck text is at 70% opacity, as in the reader (`InlineText`).
    static let struckOpacity: CGFloat = 0.7
    /// Behind highlighted text: the accent glow, as in the reader.
    static let highlight = uiColor(Theme.accentGlow)
    /// Behind inline code: the secondary background, as in the reader.
    static let codeBackground = uiColor(Theme.bgSecondary)
    /// A link's text: the accent text colour, underlined, as in the reader (171-2).
    static let link = uiColor(Theme.accentText)

    /// What a run's marks draw, as the reader draws them (`InlineText`): its font, an
    /// underline, a strike through at 70% opacity, the accent glow behind a highlight,
    /// the secondary background behind inline code, and a link in the accent text colour,
    /// underlined. `color` is the block's text colour, already faded `fadeLevels` times
    /// for ticked items, and a link's colour is faded as many times; `struckBlock` strikes
    /// the run whatever its marks (a ticked task item). A key in `markKeys` that is
    /// missing here is taken off.
    ///
    /// A link also carries UIKit's `.link`, so VoiceOver reads it as a link. The text
    /// view's delegate gives it no action, so a tap never opens it.
    func markAttributes(_ marks: EditableMarks, kind: EditorBlockKind, color: UIColor, fadeLevels: Int, struckBlock: Bool) -> [NSAttributedString.Key: Any] {
        let struck = marks.contains(.strike)
        let base = marks.link == nil ? color : Self.faded(Self.link, levels: fadeLevels)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: kind, marks: marks),
            .foregroundColor: struck ? Self.faded(base, opacity: Self.struckOpacity) : base,
        ]
        if struck || struckBlock { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if marks.contains(.underline) || marks.link != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if let href = marks.link { attributes[.link] = href }
        if marks.contains(.code) {
            attributes[.backgroundColor] = Self.codeBackground
        } else if marks.contains(.highlight) {
            attributes[.backgroundColor] = Self.highlight
        }
        return attributes
    }

    static let markKeys: [NSAttributedString.Key] = [.font, .foregroundColor, .strikethroughStyle, .underlineStyle, .backgroundColor, .link]

    /// Draws a run's marks (`markAttributes`). A hard break draws no underline or
    /// background, as the reader draws none.
    func apply(
        _ marks: EditableMarks,
        kind: EditorBlockKind,
        color: UIColor,
        fadeLevels: Int,
        struckBlock: Bool,
        to storage: NSMutableAttributedString,
        range: NSRange
    ) {
        let attributes = markAttributes(marks, kind: kind, color: color, fadeLevels: fadeLevels, struckBlock: struckBlock)
        for key in Self.markKeys where attributes[key] == nil { storage.removeAttribute(key, range: range) }
        storage.addAttributes(attributes, range: range)
        guard attributes[.underlineStyle] != nil || attributes[.backgroundColor] != nil else { return }
        let text = storage.string as NSString
        var search = range
        while search.length > 0 {
            let found = text.range(of: "\u{2028}", options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            storage.removeAttribute(.underlineStyle, range: found)
            storage.removeAttribute(.backgroundColor, range: found)
            search = NSRange(location: NSMaxRange(found), length: NSMaxRange(range) - NSMaxRange(found))
        }
    }

    /// `color` at a fraction of its opacity.
    static func faded(_ color: UIColor, opacity: CGFloat) -> UIColor {
        UIColor { traits in
            let resolved = color.resolvedColor(with: traits)
            return resolved.withAlphaComponent(resolved.cgColor.alpha * opacity)
        }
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
    /// a line's spacing apart. Inside one top-level list, a nested list sits a list's
    /// margin (0.75em) from the item above it, and so does the item after one, as the
    /// reader collapses the margins of the blocks inside an item. TextKit 2 puts a
    /// paragraph's own line spacing above its first line (measured against the reader on
    /// the simulator), so that is taken off.
    func spacingBefore(_ kind: EditorBlockKind, after previous: EditorBlockKind?) -> CGFloat {
        guard let previous else { return 0 }
        let gap: CGFloat
        if let path = kind.listPath, let previousPath = previous.listPath, path.levels[0] == previousPath.levels[0] {
            // A tick is not part of which list an item is in.
            let sibling = path.levels == previousPath.levels
            let margin = sibling ? (path.isTaskItem ? ListMetrics.taskItemGap : ListMetrics.itemGap) : Self.topMargin(kind)
            gap = margin * em + lineSpacing(for: kind)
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
        case .listItem(let path): nestedTaskList(path) ? 4 / 19.2 : 12 / 19.2
        case .paragraph: 0
        }
    }

    /// A task list inside another task list takes a smaller margin and an extra indent
    /// (`ul[data-type="taskList"] ul[data-type="taskList"]`, a descendant rule).
    static func nestedTaskList(_ path: EditorListPath) -> Bool {
        path.isTaskItem && path.levels.dropLast().contains { $0.kind == .task }
    }

    /// `BlockMargins.bottom`, for the editor's kinds.
    static func bottomMargin(_ kind: EditorBlockKind) -> CGFloat {
        switch kind {
        case .heading: 8 / 19.2
        case .listItem: 12 / 19.2
        case .paragraph: 0
        }
    }

    /// How far one list indents its items: the reader's marker column, as wide as the
    /// widest marker in the list plus its gap, and never narrower than the web's indent.
    func listIndent(kind: EditorBlockKind, itemCount: Int) -> CGFloat {
        if kind.listPath?.isTaskItem == true {
            // The reader's task row: the box, then the checkbox gap, with no minimum.
            return markerWidth(kind: kind, itemCount: itemCount) + ListMetrics.checkboxGap(em: em)
        }
        return max(ListMetrics.indent(em: em), markerWidth(kind: kind, itemCount: itemCount) + ListMetrics.markerGap(em: em))
    }

    /// Where a nested item's text starts: each list it is in indents it by that list's
    /// own marker column, as the reader nests one list's column inside the item of the
    /// list around it. `itemCounts` holds how many items each list has.
    func listIndent(path: EditorListPath, itemCounts: [EditorListLevel: Int]) -> CGFloat {
        var total: CGFloat = 0
        var insideTaskList = false
        for level in path.levels {
            let kind: EditorBlockKind = switch level.kind {
            case .bullet: .bulletItem(list: level.number)
            case .ordered: .orderedItem(list: level.number)
            case .task: .taskItem(list: level.number)
            }
            // A task list inside another is indented 1.25rem more, as the reader pads it.
            if level.kind == .task, insideTaskList { total += ListMetrics.indent(em: em) }
            if level.kind == .task { insideTaskList = true }
            total += listIndent(kind: kind, itemCount: itemCounts[level] ?? 1)
        }
        return total
    }

    /// The marker's right edge: the indent less the gap, as the reader pads it. A task
    /// box sits the checkbox gap from its text.
    func markerTrailingEdge(listIndent: CGFloat, kind: EditorBlockKind) -> CGFloat {
        listIndent - (kind.listPath?.isTaskItem == true ? ListMetrics.checkboxGap(em: em) : ListMetrics.markerGap(em: em))
    }

    /// The label for the item at `ordinal` (from 1). Stored HTML has no `start`, so
    /// numbers always begin at 1.
    static func markerLabel(kind: EditorBlockKind, ordinal: Int) -> String {
        if kind.listKind == .task { return kind.isChecked ? checkedLabel : uncheckedLabel }
        if kind.listKind == .ordered { return "\(ordinal)." }
        return bulletLabel
    }

    static let bulletLabel = "\u{2022}"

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
        return ceil(markerDrawing(label, kind: kind, fadeLevels: 0).size.width)
    }

    /// The marker as drawn: its label in the marker font and the accent colour, or for a
    /// task item the reader's box (`TaskCheckbox`): an outlined square in the tertiary
    /// text colour, or an accent square with an on-accent check, semibold, at the text's
    /// size, its baseline on the text's. `fadeLevels` is how many ticked items the item is
    /// inside; an item's own tick does not fade its own box, as on the web.
    func markerDrawing(_ label: String, kind: EditorBlockKind, fadeLevels: Int) -> MarkerDrawing {
        let font = markerFont(for: kind)
        guard Self.isCheckbox(label) else {
            let color = Self.faded(Self.marker, levels: fadeLevels)
            guard label == Self.bulletLabel else {
                return MarkerDrawing(text: NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: color]), font: font)
            }
            // The face's bullet drawn to Newsreader's disc, as the reader draws it.
            let fit = AppFonts.bulletFit(face: font.fontName)
            let bullet = font.withSize(font.pointSize * fit.scale)
            return MarkerDrawing(
                text: NSAttributedString(string: label, attributes: [.font: bullet, .foregroundColor: color]),
                font: bullet,
                drop: fit.drop * font.pointSize
            )
        }
        let checked = label == Self.checkedLabel
        let colors = (checked ? [Self.onAccent, Self.marker] : [Self.checkbox]).map { Self.faded($0, levels: fadeLevels) }
        // The point size and weight are set apart: a configuration made from the font
        // keeps the custom font's regular weight, and the box drew thinner than the reader's.
        let shape = UIImage.SymbolConfiguration(pointSize: font.pointSize, weight: .semibold)
        let configuration = shape.applying(UIImage.SymbolConfiguration(paletteColors: colors))
        guard let image = UIImage(systemName: checked ? "checkmark.square.fill" : "square", withConfiguration: configuration) else {
            return MarkerDrawing(text: NSAttributedString(string: label, attributes: [.font: font]), font: font)
        }
        return MarkerDrawing(box: image)
    }

    /// A list item's text is indented by `listIndent`, on every line; the marker is
    /// drawn in that margin by `ListItemLayoutFragment`.
    func paragraphStyle(for kind: EditorBlockKind, after previous: EditorBlockKind?, listIndent: CGFloat) -> NSParagraphStyle {
        // The serif's line, as the reader's `.serifLines()` sets it: every editable
        // block is the serif, and inline code sits inside a serif line.
        let style = AppFonts.serifParagraph()
        style.lineSpacing = lineSpacing(for: kind)
        style.paragraphSpacingBefore = spacingBefore(kind, after: previous)
        if kind.isListItem {
            style.headIndent = listIndent
            style.firstLineHeadIndent = listIndent
        }
        return style
    }
}
