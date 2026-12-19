import UIKit

extension NSAttributedString.Key {
    /// A list item's marker label ("•" or "12."), set by the controller's restyle on
    /// every character of the item. Visual only, like fonts: never read into the model.
    static let yidhanListMarker = NSAttributedString.Key("YidhanListMarker")
    /// Set on a list item inside a ticked task item, whose marker is drawn at the
    /// ticked text's opacity. Visual only.
    static let yidhanMarkerFaded = NSAttributedString.Key("YidhanMarkerFaded")
}

/// Draws a list item's marker in the margin the item's indent leaves, as the reader
/// draws it (`MarkedListView`): right-aligned in a column as wide as the list's widest
/// marker, on the first line's baseline, in the accent colour, with digits of one width
/// so numbers line up. A task item's marker is its box (`EditorStyle.markerString`).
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
        let string: NSAttributedString
        let font: UIFont
        let color: UIColor
        /// Where the marker's right edge sits, from the text container's left edge.
        let trailingEdge: CGFloat
    }

    var marker: Marker?

    private var markerString: NSAttributedString? { marker?.string }

    /// Whether the marker is a task item's box, which a tap ticks.
    var isCheckbox: Bool { marker.map { EditorStyle.isCheckbox($0.label) } ?? false }

    private func markerRect() -> CGRect? {
        guard let marker, let string = markerString, let line = textLineFragments.first else { return nil }
        let size = string.size()
        let baseline = line.typographicBounds.minY + line.glyphOrigin.y
        // The fragment's frame starts where the indented text starts (measured on the
        // iOS 27.2 simulator), so the margin lies to its left.
        let x = marker.trailingEdge - layoutFragmentFrame.minX - size.width
        return CGRect(x: x, y: baseline - marker.font.ascender, width: size.width, height: size.height)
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
        guard let string = markerString, let rect = markerRect() else { return }
        UIGraphicsPushContext(context)
        string.draw(at: CGPoint(x: point.x + rect.minX, y: point.y + rect.minY))
        UIGraphicsPopContext()
    }
}
