import UIKit

extension NSAttributedString.Key {
    /// A list item's marker label ("•" or "12."), set by the controller's restyle on
    /// every character of the item. Visual only, like fonts: never read into the model.
    static let yidhanListMarker = NSAttributedString.Key("YidhanListMarker")
    /// Set on a list item inside one or more ticked task items: how many. Its marker is
    /// faded once for each, as the web's nested `opacity: 0.6` compounds. Visual only.
    static let yidhanMarkerFaded = NSAttributedString.Key("YidhanMarkerFaded")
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

    override var renderingSurfaceBounds: CGRect {
        guard let rect = markerRect() else { return super.renderingSurfaceBounds }
        return super.renderingSurfaceBounds.union(rect)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)
        guard let marker, let rect = markerRect() else { return }
        UIGraphicsPushContext(context)
        marker.drawing.draw(at: CGPoint(x: point.x + rect.minX, y: point.y + rect.minY))
        UIGraphicsPopContext()
    }
}
