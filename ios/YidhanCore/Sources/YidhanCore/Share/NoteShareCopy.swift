import Foundation

/// The words of a note's share menu, and the names of the files it makes.
public enum NoteShareCopy {
    public static let menu = "Share"
    /// Over the items that hand out readable copies. A letter is encrypted; these are not.
    public static let copiesHeading = "These copies are not encrypted"
    public static let pdf = "Share as PDF"
    public static let print = "Print"
    public static let copyText = "Copy as text"
    public static let copied = "Copied"
    public static let copyFailedTitle = "Not copied"
    public static let copyFailedMessage = "The note could not be put on the clipboard. Try again."
    public static let ok = "OK"

    /// A file name from the title, in any script. The web keeps ASCII letters only, so a
    /// title in Tamil or Greek would lose its name; iOS takes out just what a file name
    /// cannot hold.
    public static func fileName(title: String, fileExtension: String) -> String {
        let refused = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines)
        // Not `.controlCharacters`: it also holds the joiners that Indic scripts and many
        // emoji are written with.
        let words = String(title.unicodeScalars.map {
            refused.contains($0) || $0.properties.generalCategory == .control ? " " : Character($0)
        })
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        // A leading dot hides a file.
        let name = String(words.drop { $0 == "." || $0 == " " }.prefix(50)).trimmingCharacters(in: .whitespaces)
        return (name.isEmpty ? NoteTitleRule.placeholder : name) + "." + fileExtension
    }
}
