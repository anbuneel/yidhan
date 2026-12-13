import SpikeModel
import SwiftUI
import UIKit

/// Visual attributes derived from the semantic ones. Never read back into the model.
/// Fonts are the system serif: Newsreader is not bundled in the spike.
@MainActor
enum Styling {
    static let listIndent: CGFloat = 28

    static func uiColor(_ color: Color) -> UIColor {
        // Theme colours are dynamic UIColors underneath; resolve per trait so dark mode follows.
        UIColor { traits in UIColor(color).resolvedColor(with: traits) }
    }

    static let bodyColor = uiColor(Theme.textNote)
    static let headingColor = uiColor(Theme.textPrimary)

    static func font(block: String, bold: Bool, italic: Bool) -> UIFont {
        let (size, weight, style): (CGFloat, UIFont.Weight, UIFont.TextStyle) = switch block {
        case "h1": (28, .bold, .title1)
        case "h2": (23, .semibold, .title2)
        case "h3": (20, .semibold, .title3)
        default: (17, .regular, .body)
        }
        var descriptor = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor
        if let serif = descriptor.withDesign(.serif) { descriptor = serif }
        var traits = descriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if let withTraits = descriptor.withSymbolicTraits(traits) { descriptor = withTraits }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: descriptor, size: size))
    }

    static func paragraphStyle(block: String, textList: NSTextList?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        switch block {
        case "h1", "h2", "h3":
            style.paragraphSpacingBefore = 10
            style.paragraphSpacing = 4
        case "ul", "ol":
            style.paragraphSpacing = 2
        default:
            style.paragraphSpacing = 8
        }
        if let textList {
            style.textLists = [textList]
            style.headIndent = listIndent
            style.firstLineHeadIndent = listIndent
            style.tabStops = [NSTextTab(textAlignment: .natural, location: listIndent - 8), NSTextTab(textAlignment: .natural, location: listIndent)]
            style.defaultTabInterval = listIndent
        }
        return style
    }

    static func color(block: String) -> UIColor {
        block.hasPrefix("h") ? headingColor : bodyColor
    }
}
