import SwiftUI
import UIKit
import YidhanCore

extension NSAttributedString.Key {
    /// A list item's marker label ("•" or "12."), set by the controller's restyle on
    /// every character of the item. Visual only, like fonts: never read into the model.
    static let yidhanListMarker = NSAttributedString.Key("YidhanListMarker")
    /// Set on a list item inside one or more ticked task items: how many. Its marker is
    /// faded once for each, as the web's nested `opacity: 0.6` compounds. Visual only.
    static let yidhanMarkerFaded = NSAttributedString.Key("YidhanMarkerFaded")
    /// How a quoted paragraph or code line joins the ones around it, set by the
    /// controller's restyle: a `BlockJoins` as a string. Visual only (171-3).
    static let yidhanBlockJoins = NSAttributedString.Key("YidhanBlockJoins")
    /// Set on a block inside a list item (171-4) by the controller's restyle: an
    /// `ItemInset` as a string, for the fragment to place its quote bars, code box or
    /// rule past the item's indent. Visual only.
    static let yidhanItemInset = NSAttributedString.Key("YidhanItemInset")
}

/// Where a block inside a list item draws (171-4): how many of its quotes are around the
/// list, and how far the item indents its text.
struct ItemInset: Equatable {
    var outerQuotes = 0
    var indent: CGFloat = 0

    var attributeValue: String { "\(outerQuotes) \(indent)" }

    init(outerQuotes: Int, indent: CGFloat) {
        self.outerQuotes = outerQuotes
        self.indent = indent
    }

    init?(attributeValue: String) {
        let parts = attributeValue.split(separator: " ")
        guard parts.count == 2, let outer = Int(parts[0]), let indent = Double(parts[1]) else { return nil }
        self.init(outerQuotes: outer, indent: CGFloat(indent))
    }
}

/// How a paragraph joins its neighbours, for drawing quote bars and code boxes that run
/// on without a break: how many quotes it shares with the paragraph above and below, and
/// whether the code line above and below is in the same code block.
struct BlockJoins: Equatable {
    var quotesAbove = 0
    var quotesBelow = 0
    var codeAbove = false
    var codeBelow = false

    var attributeValue: String { "\(quotesAbove) \(quotesBelow) \(codeAbove ? 1 : 0) \(codeBelow ? 1 : 0)" }

    init(quotesAbove: Int = 0, quotesBelow: Int = 0, codeAbove: Bool = false, codeBelow: Bool = false) {
        self.quotesAbove = quotesAbove
        self.quotesBelow = quotesBelow
        self.codeAbove = codeAbove
        self.codeBelow = codeBelow
    }

    init?(attributeValue value: String) {
        let parts = value.split(separator: " ").compactMap { Int($0) }
        guard parts.count == 4 else { return nil }
        self.init(quotesAbove: parts[0], quotesBelow: parts[1], codeAbove: parts[2] == 1, codeBelow: parts[3] == 1)
    }

    /// The joins of a paragraph between `above` and `below`.
    init(kind: EditorBlockKind, quotes: [Int], above: (kind: EditorBlockKind, quotes: [Int])?, below: (kind: EditorBlockKind, quotes: [Int])?) {
        func shared(_ other: [Int]) -> Int {
            var count = 0
            while count < min(quotes.count, other.count), quotes[count] == other[count] { count += 1 }
            return count
        }
        self.init(
            quotesAbove: above.map { shared($0.quotes) } ?? 0,
            quotesBelow: below.map { shared($0.quotes) } ?? 0,
            codeAbove: kind.isCode && above.map { $0.kind == kind && $0.quotes == quotes } ?? false,
            codeBelow: kind.isCode && below.map { $0.kind == kind && $0.quotes == quotes } ?? false
        )
    }
}

/// What a paragraph draws around its text (171-3), as the reader draws its blocks: a bar
/// for each quote it is in, the box of a code block, or a rule's line. Every x is from
/// the text container's left edge.
struct BlockDecoration {
    /// The quote's bar: the accent at 40% over the note's card, as the reader draws it on
    /// the same card. A code box: the secondary background with a glass border. A rule:
    /// the glass border colour. All opaque, so the slices of neighbouring paragraphs can
    /// overlap (`seamOverlap`) without a darker line where they meet.
    nonisolated static let quoteBar = blended(Theme.accent, opacity: 0.4, over: Theme.cardBg)
    nonisolated static let codeBox = dynamic(Theme.bgSecondary)
    nonisolated static let codeBorder = dynamic(Theme.glassBorder)
    nonisolated static let rule = dynamic(Theme.glassBorder)

    /// How far a bar or box slice reaches into the paragraph it joins. Each fragment is
    /// drawn on its own, at a fractional position, so slices that only meet left a faint
    /// line between them (simulator, PR #389).
    nonisolated static let seamOverlap: CGFloat = 1

    nonisolated static func dynamic(_ color: Color) -> UIColor {
        UIColor { traits in UIColor(color).resolvedColor(with: traits) }
    }

    /// `color` at `opacity` over `background`, as one opaque colour.
    nonisolated static func blended(_ color: Color, opacity: CGFloat, over background: Color) -> UIColor {
        UIColor { traits in
            var top: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            var bottom: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            UIColor(color).resolvedColor(with: traits).getRed(&top.0, green: &top.1, blue: &top.2, alpha: &top.3)
            UIColor(background).resolvedColor(with: traits).getRed(&bottom.0, green: &bottom.1, blue: &bottom.2, alpha: &bottom.3)
            let a = opacity * top.3
            return UIColor(red: top.0 * a + bottom.0 * (1 - a), green: top.1 * a + bottom.1 * (1 - a), blue: top.2 * a + bottom.2 * (1 - a), alpha: 1)
        }
    }

    var quoteDepth = 0
    /// For a block inside a list item (171-4): how many of its quotes are around the list,
    /// and how far the item indents what is in it. The bars of the quotes inside the item,
    /// and a code box or rule, start past that indent.
    var outerQuotes = 0
    var itemIndent: CGFloat = 0
    var joins = BlockJoins()
    var isCode = false
    var isRule = false
    /// The text container's width.
    var width: CGFloat = 0

    var isEmpty: Bool { quoteDepth == 0 && !isCode && !isRule }

    /// The left edge of what the quotes leave: where a code box or rule starts.
    var contentLeft: CGFloat { CGFloat(quoteDepth) * EditorStyle.quoteIndent + itemIndent }

    /// Where the bar of the quote at `level` (from 0) stands.
    func barX(level: Int) -> CGFloat {
        CGFloat(level) * EditorStyle.quoteIndent + (level >= outerQuotes ? itemIndent : 0)
    }

    /// Draws into `context` for a paragraph whose space runs from `top` to `bottom` and
    /// whose text runs from `textTop` to `textBottom`, all in the context's coordinates,
    /// with the container's left edge at `left`.
    func draw(in context: CGContext, left: CGFloat, top: CGFloat, bottom: CGFloat, textTop: CGFloat, textBottom: CGFloat) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        // A code box first, so a bar is never under it.
        let overlap = Self.seamOverlap
        if isCode {
            let boxTop = joins.codeAbove ? top - overlap : textTop - EditorStyle.codePaddingY
            let boxBottom = joins.codeBelow ? bottom + overlap : textBottom + EditorStyle.codePaddingY
            let span = horizontalSpan(left: left)
            let slice = CGRect(x: span.lowerBound, y: boxTop, width: span.upperBound - span.lowerBound, height: max(0, boxBottom - boxTop))
            // The whole box's rounded rectangle, run past the slice where the box goes
            // on, so only its own corners show.
            let reach = EditorStyle.codeCorner * 2
            let box = CGRect(
                x: slice.minX,
                y: joins.codeAbove ? slice.minY - reach : slice.minY,
                width: slice.width,
                height: slice.height + (joins.codeAbove ? reach : 0) + (joins.codeBelow ? reach : 0)
            )
            context.saveGState()
            context.clip(to: slice)
            Self.codeBox.setFill()
            UIBezierPath(roundedRect: box, cornerRadius: EditorStyle.codeCorner).fill()
            Self.codeBorder.setStroke()
            let border = UIBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerRadius: EditorStyle.codeCorner - 0.5)
            border.lineWidth = 1
            border.stroke()
            context.restoreGState()
        }
        if isRule {
            let x = horizontalSpan(left: left).lowerBound
            let y = ((textTop + textBottom) / 2).rounded(.down)
            Self.rule.setFill()
            UIRectFill(CGRect(x: x, y: y, width: EditorStyle.ruleWidth, height: 1))
        }
        guard quoteDepth > 0 else { return }
        Self.quoteBar.setFill()
        for level in 0..<quoteDepth {
            // A code box reaches past its text; the bar of the quote around it follows.
            let pad = isCode ? EditorStyle.codePaddingY : 0
            let barTop = level < joins.quotesAbove ? top - overlap : textTop - (joins.codeAbove ? 0 : pad)
            let barBottom = level < joins.quotesBelow ? bottom + overlap : textBottom + (joins.codeBelow ? 0 : pad)
            let x = left + barX(level: level)
            UIRectFill(CGRect(x: x, y: barTop, width: EditorStyle.quoteBarWidth, height: max(0, barBottom - barTop)))
        }
    }

    /// Where a code box or a rule's line runs, left to right, with the container's left
    /// edge at `left`: the box across what the quotes leave, the line centred in it.
    func horizontalSpan(left: CGFloat) -> ClosedRange<CGFloat> {
        let start = left + contentLeft
        let available = max(0, width - contentLeft)
        guard isRule else { return start...(start + available) }
        let x = start + (available - EditorStyle.ruleWidth) / 2
        return x...(x + EditorStyle.ruleWidth)
    }

    /// The area `draw` may paint, in the same coordinates.
    func bounds(left: CGFloat, top: CGFloat, bottom: CGFloat, textTop: CGFloat, textBottom: CGFloat) -> CGRect {
        let pad = isCode ? EditorStyle.codePaddingY : 0
        let low = min(top - Self.seamOverlap, textTop - pad)
        let high = max(bottom + Self.seamOverlap, textBottom + pad)
        return CGRect(x: left, y: low, width: width, height: high - low)
    }
}

/// Draws the quote bars and code box of the empty last paragraph, which has no layout
/// fragment, as `ListItemLayoutFragment` draws them for the others.
final class BlockDecorationView: UIView {
    var decoration: BlockDecoration? {
        didSet { setNeedsDisplay() }
    }
    /// The caret line's top and bottom in this view's coordinates.
    var textTop: CGFloat = 0
    var textBottom: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = nil
        contentMode = .redraw
        isUserInteractionEnabled = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: BlockDecorationView, _: UITraitCollection) in view.setNeedsDisplay() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        guard let decoration, let context = UIGraphicsGetCurrentContext() else { return }
        decoration.draw(in: context, left: 0, top: 0, bottom: bounds.height, textTop: textTop, textBottom: textBottom)
    }
}

/// A list item's marker as drawn: its label as text, or a task item's box as the
/// reader's symbol image. The item's fragment and the empty last item's `MarkerView` both
/// draw through this, so a box looks the same wherever it is.
struct MarkerDrawing {
    /// A bullet or number: the label in the marker font and colour.
    let text: NSAttributedString?
    /// A task item's box. An image, not a text attachment: a `UILabel` draws a symbol
    /// attachment as a template in its text colour and drops the palette colours.
    let box: UIImage?
    let size: CGSize
    /// From the top of the drawing to the baseline it sits on. A box's own baseline sits
    /// on the text's, as SwiftUI aligns the reader's symbol (`.firstTextBaseline`).
    let ascent: CGFloat

    /// `drop` lowers the label's baseline below the text's, in points: a bullet drawn
    /// larger than the text sits low enough to be centred where the reader's is.
    init(text: NSAttributedString, font: UIFont, drop: CGFloat = 0) {
        self.text = text
        box = nil
        size = text.size()
        ascent = font.ascender - drop
    }

    init(box: UIImage) {
        text = nil
        self.box = box
        size = box.size
        ascent = box.size.height - (box.baselineOffsetFromBottom ?? 0)
    }

    func draw(at origin: CGPoint) {
        if let box { box.draw(at: origin) } else { text?.draw(at: origin) }
    }
}

/// Draws the marker of an empty last list item, which has no layout fragment, exactly as
/// `ListItemLayoutFragment` draws the others.
final class MarkerView: UIView {
    var drawing: MarkerDrawing? {
        didSet { setNeedsDisplay() }
    }

    /// A bullet's or number's label; nil for a box.
    var text: String? { drawing?.text?.string }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = nil
        contentMode = .redraw
        // The colours are dynamic; they resolve when drawn.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: MarkerView, _: UITraitCollection) in view.setNeedsDisplay() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        drawing.map { CGSize(width: ceil($0.size.width), height: ceil($0.size.height)) } ?? .zero
    }

    override func draw(_ rect: CGRect) {
        drawing?.draw(at: .zero)
    }
}

/// Draws a list item's marker in the margin the item's indent leaves, as the reader
/// draws it (`MarkedListView`): right-aligned in a column as wide as the list's widest
/// marker, on the first line's baseline, in the accent colour, with digits of one width
/// so numbers line up. A task item's marker is its box (`EditorStyle.markerDrawing`).
///
/// The editor does not use `NSTextList`. On the iOS 27.2 simulator TextKit 2 placed
/// list text and markers itself, ignored the paragraph's indents, and drew the marker
/// in the text colour (167-3 hand-over). Whether the marker string is part of the text
/// content also changed in iOS 26 (`includesTextListMarkers`), which moves carets. With
/// markers drawn here the storage holds only the note's text, on every iOS version.
final class ListItemLayoutFragment: NSTextLayoutFragment {
    struct Marker {
        let label: String
        /// The label as drawn: text, or a task item's box.
        let drawing: MarkerDrawing
        let font: UIFont
        let color: UIColor
        /// Where the marker's right edge sits, from the text container's left edge.
        let trailingEdge: CGFloat
    }

    var marker: Marker?
    /// Quote bars, a code box or a rule's line (171-3).
    var decoration: BlockDecoration?

    /// Whether the marker is a task item's box, which a tap ticks.
    var isCheckbox: Bool { marker.map { EditorStyle.isCheckbox($0.label) } ?? false }

    private func markerRect() -> CGRect? {
        guard let marker, let line = textLineFragments.first else { return nil }
        let size = marker.drawing.size
        let baseline = line.typographicBounds.minY + line.glyphOrigin.y
        // The fragment's frame starts where the indented text starts (measured on the
        // iOS 27.2 simulator), so the margin lies to its left.
        let x = marker.trailingEdge - layoutFragmentFrame.minX - size.width
        return CGRect(x: x, y: baseline - marker.drawing.ascent, width: size.width, height: size.height)
    }

    /// Where the marker is drawn, in text container coordinates. The self-check uses it.
    var markerFrame: CGRect? {
        markerRect().map { $0.offsetBy(dx: layoutFragmentFrame.minX, dy: layoutFragmentFrame.minY) }
    }

    /// The paragraph's space and its text's top and bottom, in the fragment's own
    /// coordinates, with the container's left edge.
    ///
    /// The last paragraph before an empty last one also holds TextKit's extra line
    /// fragment, the empty line's caret line. It is not this paragraph's text, so a quote
    /// bar, code box or rule never reaches into it (simulator, PR #389). Its frame does,
    /// so the bottom is the last line of text's too.
    /// The decoration with the text container's width as it is now. TextKit 2 makes a
    /// fragment once and keeps it through a resize, so a width read when the fragment was
    /// made can be the container's before the view had its size: -40 on a zero-width
    /// view. The last block before an empty paragraph kept that width, so its code box
    /// and rule were drawn far to the left (simulator, PR #389; reproduced in UIKit on
    /// Mac Catalyst). A quote bar does not use the width, so it was right.
    var liveDecoration: BlockDecoration? {
        guard var decoration, !decoration.isEmpty else { return nil }
        if let width = textLayoutManager?.textContainer?.size.width { decoration.width = width }
        return decoration
    }

    private var decorationGeometry: (left: CGFloat, top: CGFloat, bottom: CGFloat, textTop: CGFloat, textBottom: CGFloat)? {
        let length = (textElement as? NSTextParagraph)?.attributedString.length ?? .max
        let lines = textLineFragments.filter { $0.characterRange.location < length }
        guard let first = lines.first ?? textLineFragments.first, let last = lines.last ?? textLineFragments.last else { return nil }
        let bottom = lines.count < textLineFragments.count ? last.typographicBounds.maxY : layoutFragmentFrame.height
        return (-layoutFragmentFrame.minX, 0, bottom, first.typographicBounds.minY, last.typographicBounds.maxY)
    }

    /// Where the code box or rule's line runs, left to right, in text container
    /// coordinates, as `draw` places it, for the self-check.
    var decorationXSpan: ClosedRange<CGFloat>? {
        guard let decoration = liveDecoration, decoration.isCode || decoration.isRule, let geometry = decorationGeometry else { return nil }
        let span = decoration.horizontalSpan(left: geometry.left)
        return (span.lowerBound + layoutFragmentFrame.minX)...(span.upperBound + layoutFragmentFrame.minX)
    }

    /// Where the paragraph's own text runs, top to bottom, in text container
    /// coordinates, for the self-check.
    var decorationTextSpan: ClosedRange<CGFloat>? {
        decorationGeometry.map { ($0.textTop + layoutFragmentFrame.minY)...($0.textBottom + layoutFragmentFrame.minY) }
    }

    override var renderingSurfaceBounds: CGRect {
        var bounds = super.renderingSurfaceBounds
        if let rect = markerRect() { bounds = bounds.union(rect) }
        if let decoration = liveDecoration, let geometry = decorationGeometry {
            bounds = bounds.union(decoration.bounds(left: geometry.left, top: geometry.top, bottom: geometry.bottom, textTop: geometry.textTop, textBottom: geometry.textBottom))
        }
        return bounds
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        // Behind the text: a code box under its letters.
        if let decoration = liveDecoration, let geometry = decorationGeometry {
            decoration.draw(
                in: context,
                left: point.x + geometry.left,
                top: point.y + geometry.top,
                bottom: point.y + geometry.bottom,
                textTop: point.y + geometry.textTop,
                textBottom: point.y + geometry.textBottom
            )
        }
        super.draw(at: point, in: context)
        guard let marker, let rect = markerRect() else { return }
        UIGraphicsPushContext(context)
        marker.drawing.draw(at: CGPoint(x: point.x + rect.minX, y: point.y + rect.minY))
        UIGraphicsPopContext()
    }
}
