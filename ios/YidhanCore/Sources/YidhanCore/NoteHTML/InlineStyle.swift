import Foundation

/// What a run's marks mean for display, combined. The app turns this into fonts and
/// colours; keeping the combining rules here lets `swift test` cover them.
///
/// Marks combine: a run inside `<a><em><strong>` is bold, italic and a link. Marks the
/// renderer has no style for (`InlineMark.Kind.other`) change nothing, so their text
/// still shows as plain text.
public struct InlineStyle: Equatable, Sendable {
    /// A run's background. Where two marks both paint one, the inner one wins, as nested
    /// backgrounds stack on the web.
    public enum Background: Equatable, Sendable {
        case highlight
        case code
    }

    public var isBold = false
    public var isItalic = false
    public var isUnderlined = false
    public var isStruck = false
    public var isCode = false
    public var background: Background?
    /// The URL to open, only when the innermost link's target passes `LinkPolicy`. A link
    /// that does not pass is plain text: no link colour, no underline, nothing to open.
    public var link: URL?

    public init(
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderlined: Bool = false,
        isStruck: Bool = false,
        isCode: Bool = false,
        background: Background? = nil,
        link: URL? = nil
    ) {
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStruck = isStruck
        self.isCode = isCode
        self.background = background
        self.link = link
    }

    /// The combined style of marks given outermost first, as `InlineRun.marks` holds them.
    public init(marks: [InlineMark]) {
        var innermostLink: InlineMark?
        for mark in marks {
            switch mark.kind {
            case .bold: isBold = true
            case .italic: isItalic = true
            case .underline: isUnderlined = true
            case .strike: isStruck = true
            case .code:
                isCode = true
                background = .code
            case .highlight: background = .highlight
            case .link: innermostLink = mark
            case .other: break
            }
        }
        link = innermostLink.flatMap { LinkPolicy.openableURL(for: $0.attributes.value(of: "href")) }
    }
}

extension InlineRun {
    /// This run's marks, combined.
    public var style: InlineStyle { InlineStyle(marks: marks) }
}
