import SwiftUI
import YidhanCore

/// Builds a block's styled text from its display runs (`InlineRun.runs(for:)`).
///
/// Marks follow src/index.css: bold is semibold, italic is italic, underline and links
/// are underlined, strike is struck through at 70% opacity, highlight paints the accent
/// glow behind the text, and inline code is monospaced on the secondary background.
/// A link takes the accent text colour and opens only when `LinkPolicy` allows its
/// target; any other link is plain text. Runs with no marks carry no attributes, so they
/// take the block's font and colour exactly as before marks were rendered.
enum InlineText {
    static func attributed(_ runs: [InlineRun], style: NoteTextStyle, struck: Bool, scale: CGFloat = 1) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            var piece = AttributedString(run.text)
            if !run.isHardBreak {
                apply(run.style, to: &piece, block: style, struck: struck, scale: scale)
            }
            result += piece
        }
        return result
    }

    private static func apply(_ marks: InlineStyle, to piece: inout AttributedString, block: NoteTextStyle, struck: Bool, scale: CGFloat) {
        if struck || marks.isStruck { piece.strikethroughStyle = .single }
        guard marks != InlineStyle() else { return }

        if marks.isBold || marks.isItalic || marks.isCode {
            piece.font = ReadingFonts.font(block.role, style: marks, scale: scale)
        }
        var color = block.color
        if let url = marks.link {
            piece.link = url
            color = Theme.accentText
            piece.underlineStyle = .single
        }
        if marks.isUnderlined { piece.underlineStyle = .single }
        if marks.isStruck { color = color.opacity(0.7) }
        if marks.link != nil || marks.isStruck { piece.foregroundColor = color }
        switch marks.background {
        case .highlight: piece.backgroundColor = Theme.accentGlow
        case .code: piece.backgroundColor = Theme.bgSecondary
        case nil: break
        }
    }
}

extension EnvironmentValues {
    /// True inside a checked task item: the web strikes through everything in it
    /// (`li[data-checked="true"] > div { text-decoration: line-through }`), nested lists
    /// included, since a text decoration cannot be undone by a descendant.
    @Entry var noteTextStruck = false
}
