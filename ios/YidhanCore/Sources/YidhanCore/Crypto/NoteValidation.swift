import Foundation

/// The limits the web puts on a note before it encrypts it (`src/utils/validation.ts`).
///
/// Lengths are UTF-16 code units, because the web counts with `String.length`. Swift's
/// `count` counts characters: one emoji is 1 there and 2 or more here. A title this
/// build stored over the limit would make every web save of that note fail.
public enum NoteValidation {
    public static let maxTitleUTF16Count = 200
    public static let maxContentUTF16Count = 500_000

    public enum Failure: Error, Equatable {
        case titleTooLong
        case contentTooLong
    }

    /// The title as it is stored: trimmed, and refused when the trimmed text is over 200
    /// UTF-16 code units. A title is plain text. It is not escaped and not sanitized.
    public static func validatedTitle(_ title: String) throws(Failure) -> String {
        let trimmed = ecmaScriptTrim(title)
        guard trimmed.utf16.count <= maxTitleUTF16Count else { throw .titleTooLong }
        return trimmed
    }

    /// Refuses content over 500,000 UTF-16 code units.
    public static func validateContentLength(_ content: String) throws(Failure) {
        guard content.utf16.count <= maxContentUTF16Count else { throw .contentTooLong }
    }

    /// `String.prototype.trim`: removes ECMAScript WhiteSpace and LineTerminator code
    /// points from both ends.
    ///
    /// `trimmingCharacters(in: .whitespacesAndNewlines)` is not the same set: it removes
    /// U+0085, which JavaScript keeps, and keeps U+FEFF, which JavaScript removes. This
    /// also works on scalars, not characters, so a space followed by a combining mark is
    /// trimmed as JavaScript trims it.
    static func ecmaScriptTrim(_ string: String) -> String {
        let scalars = string.unicodeScalars
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end, isECMAScriptWhitespace(scalars[start]) {
            start = scalars.index(after: start)
        }
        while end > start {
            let previous = scalars.index(before: end)
            guard isECMAScriptWhitespace(scalars[previous]) else { break }
            end = previous
        }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    private static func isECMAScriptWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0009, 0x000A, 0x000B, 0x000C, 0x000D, // tab, LF, VT, FF, CR
             0x0020, 0x00A0, 0x1680,                 // space, no-break space, ogham space
             0x2000...0x200A,                        // en quad to hair space
             0x2028, 0x2029,                         // line and paragraph separators
             0x202F, 0x205F, 0x3000,                 // narrow no-break, math, ideographic
             0xFEFF:                                 // byte order mark
            true
        default:
            false
        }
    }
}

/// A title and content that have passed the web's limits. `NoteCipher.encrypt` takes
/// only this, so an over-long title cannot be encrypted and stored.
///
/// Content is not sanitized here. The web runs `sanitizeHtml` before it encrypts; the
/// Swift side of that is the note HTML schema, in milestone 167.
public struct ValidatedNote: Equatable, Sendable {
    /// The trimmed title.
    public let title: String
    public let content: String

    public init(title: String, content: String) throws(NoteValidation.Failure) {
        self.title = try NoteValidation.validatedTitle(title)
        try NoteValidation.validateContentLength(content)
        self.content = content
    }
}
