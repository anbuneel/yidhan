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

    /// A code block's text: the reader's `CodeBlockView`, Courier Prime with 8pt line
    /// spacing (171-3).
    static let codeBlockText = NoteTextStyle(role: .codeBlock, color: Theme.textNote, lineSpacing: 8)

    /// The reader's text style for a paragraph of this kind. In a quote, paragraphs and
    /// list items take the quote's italic display style; a heading or code block keeps
    /// its own, as the reader sets them (`NoteBlockView`).
    static func textStyle(for kind: EditorBlockKind, quoted: Bool = false) -> NoteTextStyle {
        switch kind {
        case .heading(let level): .heading(level: level.rawValue)
        case .codeBlock: codeBlockText
        case .paragraph, .listItem, .horizontalRule: quoted ? .blockquote : .body
        case .inItem(_, let leaf): textStyle(for: leaf, quoted: quoted)
        }
    }

    func font(for kind: EditorBlockKind, quoted: Bool = false, marks: EditableMarks) -> UIFont {
        ReadingFonts.uiFont(
            Self.textStyle(for: kind, quoted: quoted).role,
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
    func markAttributes(_ marks: EditableMarks, kind: EditorBlockKind, quoted: Bool = false, color: UIColor, fadeLevels: Int, struckBlock: Bool) -> [NSAttributedString.Key: Any] {
        let struck = marks.contains(.strike)
        let base = marks.link == nil ? color : Self.faded(Self.link, levels: fadeLevels)
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font(for: kind, quoted: quoted, marks: marks),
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
        quoted: Bool = false,
        color: UIColor,
        fadeLevels: Int,
        struckBlock: Bool,
        to storage: NSMutableAttributedString,
        range: NSRange
    ) {
        var attributes = markAttributes(marks, kind: kind, quoted: quoted, color: color, fadeLevels: fadeLevels, struckBlock: struckBlock)
        // A rule's one character is never seen: the fragment draws the line (171-3).
        if kind.isRule { attributes[.foregroundColor] = UIColor.clear }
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

    static let quoteText = uiColor(Theme.textSecondary)

    func color(for kind: EditorBlockKind, quoted: Bool = false) -> UIColor {
        switch kind.leafKind {
        case .heading: Self.textPrimary
        case .codeBlock: Self.textNote
        default: quoted ? Self.quoteText : Self.textNote
        }
    }

    /// Line spacing in points: the reader's `NoteTextStyle.lineSpacing`, scaled.
    func lineSpacing(for kind: EditorBlockKind, quoted: Bool = false) -> CGFloat {
        // A rule's line is one point tall, as the reader's rule is (`ruleLineHeight`).
        if kind.isRule { return 0 }
        return Self.textStyle(for: kind, quoted: quoted).lineSpacing * em / ReadingFonts.bodySize
    }

    // MARK: Quotes, code blocks and rules (171-3)

    /// How far each quote indents what is in it: the reader's 24pt leading padding.
    nonisolated static let quoteIndent: CGFloat = 24
    /// The quote's bar: 2pt at the quote's left edge (`BlockDecoration` draws it).
    nonisolated static let quoteBarWidth: CGFloat = 2
    /// A code block's box: the reader's padding and corner.
    nonisolated static let codePaddingX: CGFloat = 20
    nonisolated static let codePaddingY: CGFloat = 16
    nonisolated static let codeCorner: CGFloat = 8
    /// A rule: a 96 by 1 hairline, centred.
    nonisolated static let ruleWidth: CGFloat = 96
    /// A rule's paragraph is one point tall, so its margins alone space it, as the
    /// reader's 1pt rule view is spaced. A text line there added about 9pt above and 8pt
    /// below (simulator, PR #389).
    nonisolated static let ruleLineHeight: CGFloat = 1
    /// Tab stops in code: every 28pt from where the code's text starts, as the reader's
    /// text lays a tab out from its own left edge. A paragraph's tab stops count from
    /// the container's edge, so the code's padding moved the first one to 8pt.
    nonisolated static let tabInterval: CGFloat = 28

    /// The space above a paragraph, as the reader spaces blocks: 1em between top-level
    /// blocks, or a larger margin that collapses with it; list items sit `itemGap` plus
    /// a line's spacing apart. Inside one top-level list, a nested list sits a list's
    /// margin (0.75em) from the item above it, and so does the item after one, as the
    /// reader collapses the margins of the blocks inside an item. TextKit 2 puts a
    /// paragraph's own line spacing above its first line (measured against the reader on
    /// the simulator), so that is taken off.
    ///
    /// Quotes (171-3): blocks are spaced where they are siblings, as the reader's
    /// `NoteBlocksView` spaces them: 1em apart at the top level, and only by their own
    /// margins inside a quote. A block that holds a quote the other is not in counts as
    /// the quote. A code block's box adds its padding above its first line and below its
    /// last, and its lines sit a line's spacing apart.
    func spacingBefore(_ kind: EditorBlockKind, quotes: [Int] = [], after previous: EditorBlockKind?, previousQuotes: [Int] = []) -> CGFloat {
        guard let previous else { return Self.codePadding(kind) }
        let quoted = !quotes.isEmpty
        let spacing = lineSpacing(for: kind, quoted: quoted)
        if kind.isCode, kind == previous, quotes == previousQuotes { return 0 }
        let gap: CGFloat
        if kind.isInItem || previous.isInItem, let levels = Self.itemLevels(kind), let previousLevels = Self.itemLevels(previous),
           levels[0] == previousLevels[0] {
            gap = itemBlockGap(kind, levels: levels, quotes: quotes, after: previous, previousLevels: previousLevels, previousQuotes: previousQuotes)
        } else if quotes == previousQuotes, let path = kind.listPath, let previousPath = previous.listPath, path.levels[0] == previousPath.levels[0] {
            // A tick is not part of which list an item is in.
            let sibling = path.levels == previousPath.levels
            let margin = sibling ? (path.isTaskItem ? ListMetrics.taskItemGap : ListMetrics.itemGap) : Self.topMargin(kind)
            gap = margin * em + spacing
        } else {
            var shared = 0
            while shared < min(quotes.count, previousQuotes.count), quotes[shared] == previousQuotes[shared] { shared += 1 }
            let base: CGFloat = shared == 0 ? 1 : 0
            let above = previousQuotes.count > shared ? Self.quoteMargin : Self.bottomMargin(previous)
            let below = quotes.count > shared ? Self.quoteMargin : Self.topMargin(kind)
            gap = max(base, above, below) * em + Self.codePadding(previous) + Self.codePadding(kind)
        }
        return max(0, gap - spacing)
    }

    /// The levels of the item a paragraph is in: an item's own, or the item a block inside
    /// one belongs to (171-4).
    static func itemLevels(_ kind: EditorBlockKind) -> [EditorListLevel]? {
        kind.listPath?.levels ?? kind.itemLevels
    }

    /// The gap above a paragraph when it or the one above is a block inside an item, both
    /// in one top-level list (171-4). An item's blocks are spaced by their own margins, as
    /// the web collapses them inside an `li`: a paragraph has none, so a second paragraph
    /// sits right under the first, a line's spacing below it, as in the reader. A new
    /// item keeps its gap from the item above, and a nested list its margin from the
    /// block above it and from the block after it.
    func itemBlockGap(
        _ kind: EditorBlockKind,
        levels: [EditorListLevel],
        quotes: [Int],
        after previous: EditorBlockKind,
        previousLevels: [EditorListLevel],
        previousQuotes: [Int]
    ) -> CGFloat {
        let listMargin: CGFloat = 12 / 19.2
        var margins: [CGFloat] = []
        if let path = kind.listPath {
            if levels.count > previousLevels.count {
                // A nested list starts after a block inside its parent item.
                margins.append(Self.topMargin(kind))
            } else if levels.count == previousLevels.count {
                // The next item of the same list.
                margins.append(path.isTaskItem ? ListMetrics.taskItemGap : ListMetrics.itemGap)
            } else {
                // A nested list ends before an item of a list around it.
                margins.append(listMargin)
            }
        } else {
            margins.append(Self.topMargin(kind.leafKind))
            // A nested list ends before a block of its parent item.
            if previousLevels.count > levels.count { margins.append(listMargin) }
        }
        // An item's first paragraph has no bottom margin; a block inside an item has its own.
        if previous.isInItem { margins.append(Self.bottomMargin(previous.leafKind)) }
        var shared = 0
        while shared < min(quotes.count, previousQuotes.count), quotes[shared] == previousQuotes[shared] { shared += 1 }
        if quotes.count > shared || previousQuotes.count > shared { margins.append(Self.quoteMargin) }
        // The reader adds an item's line spacing between the blocks inside it, as each
        // line on the web keeps its full line height (`ListMetrics.leading`).
        let leading = lineSpacing(for: .paragraph, quoted: !quotes.isEmpty)
        return (margins.max() ?? 0) * em + leading + Self.codePadding(previous) + Self.codePadding(kind)
    }

    /// The reader's padding above or below a code block's text.
    static func codePadding(_ kind: EditorBlockKind) -> CGFloat { kind.isCode ? codePaddingY : 0 }

    /// `BlockMargins` for a blockquote.
    static let quoteMargin: CGFloat = 28 / 19.2

    /// `BlockMargins.top`, for the editor's kinds.
    static func topMargin(_ kind: EditorBlockKind) -> CGFloat {
        switch kind {
        case .heading(.one): 32 / 19.2
        case .heading(.two): 28 / 19.2
        case .heading(.three): 24 / 19.2
        case .listItem(let path): nestedTaskList(path) ? 4 / 19.2 : 12 / 19.2
        case .codeBlock: 20 / 19.2
        case .horizontalRule: 40 / 19.2
        case .paragraph: 0
        case .inItem(_, let leaf): topMargin(leaf)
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
        case .codeBlock: 20 / 19.2
        case .horizontalRule: 40 / 19.2
        case .paragraph: 0
        // Only met when the list ends after it: the list's margin, or its own if larger.
        case .inItem(_, let leaf): max(12 / 19.2, bottomMargin(leaf))
        }
    }

    /// How far one list indents its items: the reader's marker column, as wide as the
    /// widest marker in the list plus its gap, and never narrower than the web's indent.
    func listIndent(kind: EditorBlockKind, itemCount: Int, quoted: Bool = false) -> CGFloat {
        if kind.listPath?.isTaskItem == true {
            // The reader's task row: the box, then the checkbox gap, with no minimum.
            return markerWidth(kind: kind, itemCount: itemCount, quoted: quoted) + ListMetrics.checkboxGap(em: em)
        }
        return max(ListMetrics.indent(em: em), markerWidth(kind: kind, itemCount: itemCount, quoted: quoted) + ListMetrics.markerGap(em: em))
    }

    /// Where a nested item's text starts: each list it is in indents it by that list's
    /// own marker column, as the reader nests one list's column inside the item of the
    /// list around it. `itemCounts` holds how many items each list has.
    func listIndent(path: EditorListPath, itemCounts: [EditorListLevel: Int], quoted: Bool = false) -> CGFloat {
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
            total += listIndent(kind: kind, itemCount: itemCounts[level] ?? 1, quoted: quoted)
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
    func markerFont(for kind: EditorBlockKind, quoted: Bool = false) -> UIFont {
        let base = font(for: kind, quoted: quoted, marks: [])
        let digits: [UIFontDescriptor.FeatureKey: Int] = [.type: kNumberSpacingType, .selector: kMonospacedNumbersSelector]
        let descriptor = base.fontDescriptor.addingAttributes([.featureSettings: [digits]])
        return UIFont(descriptor: descriptor, size: base.pointSize)
    }

    /// The width of the widest marker in a list of this length.
    func markerWidth(kind: EditorBlockKind, itemCount: Int, quoted: Bool = false) -> CGFloat {
        let label = Self.markerLabel(kind: kind, ordinal: max(itemCount, 1))
        return ceil(markerDrawing(label, kind: kind, quoted: quoted, fadeLevels: 0).size.width)
    }

    /// The marker as drawn: its label in the marker font and the accent colour, or for a
    /// task item the reader's box (`TaskCheckbox`): an outlined square in the tertiary
    /// text colour, or an accent square with an on-accent check, semibold, at the text's
    /// size, its baseline on the text's. `fadeLevels` is how many ticked items the item is
    /// inside; an item's own tick does not fade its own box, as on the web.
    func markerDrawing(_ label: String, kind: EditorBlockKind, quoted: Bool = false, fadeLevels: Int) -> MarkerDrawing {
        let font = markerFont(for: kind, quoted: quoted)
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
    ///
    /// Each quote the paragraph is in indents it by `quoteIndent` more; the bars are drawn
    /// in that margin. A code line sits inside its box's padding, and wraps there: the
    /// reader scrolls a long line sideways instead, which a text view cannot do for one
    /// paragraph (171-3).
    ///
    /// An alignment (171-4) sets the paragraph's own: left, centre and right as the reader
    /// draws them, and justify as the web justifies (the reader's SwiftUI text cannot, and
    /// shows it left aligned). A list item's marker stays in the margin.
    ///
    /// A block inside an item (171-4) is indented as far as the item's text, with no
    /// marker; the quotes inside the item indent it from there. `listIndent` is its item's.
    func paragraphStyle(
        for kind: EditorBlockKind,
        quotes: [Int] = [],
        align: TextAlign? = nil,
        after previous: EditorBlockKind?,
        previousQuotes: [Int] = [],
        listIndent: CGFloat
    ) -> NSParagraphStyle {
        // The serif's line, as the reader's `.serifLines()` sets it. A code block is
        // Courier Prime and keeps its own line, as the reader's code block does; inline
        // code sits inside a serif line.
        let style = kind.isCode ? NSMutableParagraphStyle() : AppFonts.serifParagraph()
        switch kind.holdsAlignment ? align : nil {
        case .left: style.alignment = .left
        case .center: style.alignment = .center
        case .right: style.alignment = .right
        case .justify: style.alignment = .justified
        case nil: style.alignment = .natural
        }
        style.lineSpacing = lineSpacing(for: kind, quoted: !quotes.isEmpty)
        style.paragraphSpacingBefore = spacingBefore(kind, quotes: quotes, after: previous, previousQuotes: previousQuotes)
        var indent = CGFloat(quotes.count) * Self.quoteIndent
        if kind.isListItem || kind.isInItem { indent += listIndent }
        if kind.isCode {
            indent += Self.codePaddingX
            style.tailIndent = -Self.codePaddingX
            style.tabStops = (1...24).map { NSTextTab(textAlignment: .natural, location: indent + CGFloat($0) * Self.tabInterval) }
            style.defaultTabInterval = Self.tabInterval
        }
        if kind.isRule {
            style.minimumLineHeight = Self.ruleLineHeight
            style.maximumLineHeight = Self.ruleLineHeight
        }
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        return style
    }
}
