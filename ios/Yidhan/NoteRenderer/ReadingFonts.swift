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
/// The body is the web's 1.2rem, about 19pt. It was 17, iOS's own body size, but
/// Newsreader's lowercase letters are about 19% shorter than SF's, so it read like 14
/// (`DECISIONS.md`, 2026-12-16). Headings grow less than the web's ratios would make
/// them, so a heading 1 never passes the note's title.
enum ReadingFonts {
    /// The note body in points at the default Dynamic Type setting. 1em for block margins,
    /// list indents and line spacing, in the reader and the editor.
    static let bodySize: CGFloat = 19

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

        /// Base point size at the default Dynamic Type setting.
        var baseSize: CGFloat {
            switch self {
            case .body: ReadingFonts.bodySize
            case .heading1: 32
            case .heading2: 26
            case .heading3: 21
            case .blockquote: 21
            case .codeBlock: 15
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

        /// `inlineCodeTextStyle` for the editor's `UIFont`.
        var uiInlineCodeTextStyle: UIFont.TextStyle {
            switch self {
            case .body: .subheadline
            case .heading1: .title2
            case .heading2: .title3
            case .heading3: .body
            case .blockquote: .body
            case .codeBlock: .subheadline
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

    /// The same face and size as `font(_:style:)`, as a `UIFont` for the editor's text
    /// view (`ios/Yidhan/Editor/`). Inline code is Courier Prime at 0.9em of its block.
    /// Scaled with Dynamic Type for `traits` along the same curve as
    /// `Font.custom(_:size:relativeTo:)`, so a note looks the same read and edited.
    static func uiFont(_ role: Role, bold: Bool, italic: Bool, code: Bool = false, traits: UITraitCollection) -> UIFont {
        let family: Family = role == .codeBlock || code ? .mono : .serif
        let isBold = role.isBold || bold
        let isItalic = role.isItalic || italic
        let size = code ? role.inlineCodeSize : role.baseSize
        let textStyle = code ? role.uiInlineCodeTextStyle : role.uiTextStyle
        let metrics = UIFontMetrics(forTextStyle: textStyle)
        if let base = UIFont(name: family.postScriptName(bold: isBold, italic: isItalic), size: size) {
            return metrics.scaledFont(for: base, compatibleWith: traits)
        }
        var descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: textStyle, compatibleWith: traits)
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
