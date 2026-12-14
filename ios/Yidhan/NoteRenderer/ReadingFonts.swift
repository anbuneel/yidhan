import SwiftUI
import UIKit
import YidhanCore

/// The one place that names the note's fonts.
///
/// Uses the bundled Newsreader 16pt and Courier Prime TTF faces (registered through
/// `UIAppFonts` in `Info.plist`, licences beside the fonts in `ios/Yidhan/Fonts/`).
/// Every role uses `Font.custom(name, size:, relativeTo:)` tied to a system text style so
/// Dynamic Type scales it. If a font file fails to load, that face falls back to the
/// matching system serif or monospaced font instead of drawing nothing.
///
/// Sizes follow the web's ratios (src/index.css, `.rich-text-editor .ProseMirror`): body
/// 1.2rem, h1 2.25rem, h2 1.75rem, h3 1.35rem, blockquote 1.35rem italic, code block
/// 0.9rem, inline code 0.9em of its surrounding text. Scaled from iOS's 17pt body size.
enum ReadingFonts {
    enum Role {
        case body, heading1, heading2, heading3, blockquote, codeBlock

        var isBold: Bool {
            switch self {
            case .heading1, .heading2, .heading3: true
            case .body, .blockquote, .codeBlock: false
            }
        }

        var isItalic: Bool {
            self == .blockquote
        }

        /// Base point size at the default Dynamic Type setting (17pt body = 1.2rem on web).
        var baseSize: CGFloat {
            switch self {
            case .body: 17
            case .heading1: 32       // 2.25 / 1.2 * 17
            case .heading2: 25       // 1.75 / 1.2 * 17
            case .heading3: 19       // 1.35 / 1.2 * 17
            case .blockquote: 19     // 1.35 / 1.2 * 17
            case .codeBlock: 13      // 0.9 / 1.2 * 17
            }
        }

        var uiTextStyle: UIFont.TextStyle {
            switch self {
            case .body: .body
            case .heading1: .title1
            case .heading2: .title2
            case .heading3: .title3
            case .blockquote: .title3
            case .codeBlock: .subheadline
            }
        }

        var textStyle: Font.TextStyle {
            switch self {
            case .body: .body
            case .heading1: .title
            case .heading2: .title2
            case .heading3: .title3
            case .blockquote: .title3
            case .codeBlock: .subheadline
            }
        }

        /// `code` inside text: 0.9em of the surrounding text, tied to one text style down
        /// so it scales with Dynamic Type.
        var inlineCodeSize: CGFloat {
            switch self {
            case .codeBlock: baseSize
            default: (baseSize * 0.9).rounded()
            }
        }

        var inlineCodeTextStyle: Font.TextStyle {
            switch self {
            case .body: .subheadline
            case .heading1: .title2
            case .heading2: .title3
            case .heading3: .body
            case .blockquote: .body
            case .codeBlock: .subheadline
            }
        }
    }

    private enum Family {
        case serif
        case mono

        var fallbackDesign: Font.Design {
            switch self {
            case .serif: .serif
            case .mono: .monospaced
            }
        }

        func postScriptName(bold: Bool, italic: Bool) -> String {
            switch (self, bold, italic) {
            case (.serif, false, false): "Newsreader16pt-Regular"
            case (.serif, false, true): "Newsreader16pt-Italic"
            case (.serif, true, false): "Newsreader16pt-SemiBold"
            case (.serif, true, true): "Newsreader16pt-SemiBoldItalic"
            case (.mono, false, false): "CourierPrime-Regular"
            case (.mono, false, true): "CourierPrime-Italic"
            case (.mono, true, false): "CourierPrime-Bold"
            case (.mono, true, true): "CourierPrime-BoldItalic"
            }
        }
    }

    /// `scale` is the reading text size (`readingScale`), applied before Dynamic Type.
    static func font(_ role: Role, scale: CGFloat = 1) -> Font {
        let family: Family = role == .codeBlock ? .mono : .serif
        return resolvedFont(
            family: family,
            size: role.baseSize * scale,
            textStyle: role.textStyle,
            bold: role.isBold,
            italic: role.isItalic
        )
    }

    /// The font of a marked run in a block of this role. Bold is semibold in Newsreader
    /// (bold in Courier Prime), and inline code is Courier Prime at 0.9em of its block.
    static func font(_ role: Role, style: InlineStyle, scale: CGFloat = 1) -> Font {
        let isCode = style.isCode || role == .codeBlock
        let family: Family = isCode ? .mono : .serif
        let size = (style.isCode ? role.inlineCodeSize : role.baseSize) * scale
        let textStyle = style.isCode ? role.inlineCodeTextStyle : role.textStyle
        return resolvedFont(
            family: family,
            size: size,
            textStyle: textStyle,
            bold: role.isBold || style.isBold,
            italic: role.isItalic || style.isItalic
        )
    }

    /// The same face and size as `font(_:style:)` for a run that is not code, as a
    /// `UIFont` for the editor's text view (`ios/Yidhan/Editor/`). Scaled with Dynamic
    /// Type for `traits` along the same curve as `Font.custom(_:size:relativeTo:)`, so a
    /// note looks the same read and edited.
    static func uiFont(_ role: Role, bold: Bool, italic: Bool, traits: UITraitCollection) -> UIFont {
        let family: Family = role == .codeBlock ? .mono : .serif
        let isBold = role.isBold || bold
        let isItalic = role.isItalic || italic
        let metrics = UIFontMetrics(forTextStyle: role.uiTextStyle)
        if let base = UIFont(name: family.postScriptName(bold: isBold, italic: isItalic), size: role.baseSize) {
            return metrics.scaledFont(for: base, compatibleWith: traits)
        }
        var descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: role.uiTextStyle, compatibleWith: traits)
        descriptor = descriptor.withDesign(family == .mono ? .monospaced : .serif) ?? descriptor
        var symbolic = descriptor.symbolicTraits
        if isBold { symbolic.insert(.traitBold) }
        if isItalic { symbolic.insert(.traitItalic) }
        descriptor = descriptor.withSymbolicTraits(symbolic) ?? descriptor
        return UIFont(descriptor: descriptor, size: 0)
    }

    /// A list marker: the block's own face, with digits of one width so "10." and
    /// "1000." line up with the numbers above them.
    static func marker(_ role: Role, scale: CGFloat = 1) -> Font {
        font(role, scale: scale).monospacedDigit()
    }

    private static func resolvedFont(
        family: Family,
        size: CGFloat,
        textStyle: Font.TextStyle,
        bold: Bool,
        italic: Bool
    ) -> Font {
        let name = family.postScriptName(bold: bold, italic: italic)
        if UIFont(name: name, size: size) != nil {
            return .custom(name, size: size, relativeTo: textStyle)
        }
        var fallback = Font.system(textStyle, design: family.fallbackDesign)
        if bold { fallback = fallback.weight(.semibold) }
        if italic { fallback = fallback.italic() }
        return fallback
    }
}
