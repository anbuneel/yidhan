import SwiftUI

/// The one place that names the note's fonts.
///
/// For now these are system fonts: the serif design stands in for Newsreader and the
/// monospaced design for Courier Prime. Bundling those two as OTF, with their licences,
/// is a later step; when it lands, only this file changes. Every role is tied to a text
/// style, so Dynamic Type scales it. With custom fonts that means
/// `Font.custom(name, size:, relativeTo:)` with the same text style.
///
/// Sizes follow the web's ratios (src/index.css, `.rich-text-editor .ProseMirror`): body
/// 1.2rem, h1 2.25rem, h2 1.75rem, h3 1.35rem, blockquote 1.35rem italic, code block 0.9rem.
enum ReadingFonts {
    enum Role {
        case body, heading1, heading2, heading3, blockquote, codeBlock
    }

    static func font(_ role: Role) -> Font {
        switch role {
        case .body: .system(.body, design: .serif)
        case .heading1: .system(.title, design: .serif).weight(.semibold)
        case .heading2: .system(.title2, design: .serif).weight(.semibold)
        case .heading3: .system(.title3, design: .serif).weight(.semibold)
        case .blockquote: .system(.title3, design: .serif).italic()
        case .codeBlock: .system(.subheadline, design: .monospaced)
        }
    }
}
