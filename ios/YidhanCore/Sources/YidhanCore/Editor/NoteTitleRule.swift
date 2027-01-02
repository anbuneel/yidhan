import Foundation

/// The title field's rule (the plan's "Title rule"; `validateNoteTitle` in
/// `src/utils/validation.ts`). A title is plain text: stored as typed, trimmed of
/// JavaScript whitespace at both ends, and refused when the trimmed text is over 200
/// UTF-16 code units. It is never parsed as HTML and never sanitized, so `<b>` and `&amp;`
/// are stored as those characters and shown as text.
///
/// A title over the limit fails the whole save, body included, as on the web: the web
/// encrypts title and body together, and `validateNoteTitle` throws before anything is
/// written (`createEncryptedNote`, `updateEncryptedNote`). `NoteSavePipeline` does the
/// same. The words stay on screen, and the next save after a shorter title writes both.
public enum NoteTitleRule {
    public static let maxUTF16Count = NoteValidation.maxTitleUTF16Count

    /// The web's error text for a title over the limit (`validateNoteTitle`).
    public static let tooLongMessage = "Title must be less than \(NoteValidation.maxTitleUTF16Count) characters"

    /// The web's placeholders for an empty title and an empty body (`Editor.tsx`,
    /// `RichTextEditor.tsx`).
    public static let placeholder = "Add a title"
    public static let bodyPlaceholder = "Start writing."
    /// What an untitled note is called where a name is needed, as in a PDF's properties.
    public static let untitled = "Untitled"

    /// What a save stores for this typed title, or nil when it is over the limit.
    public static func storedTitle(_ typed: String) -> String? {
        try? NoteValidation.validatedTitle(typed)
    }

    /// How many UTF-16 code units the stored title would have.
    public static func storedLength(_ typed: String) -> Int {
        NoteValidation.ecmaScriptTrim(typed).utf16.count
    }

    public static func isTooLong(_ typed: String) -> Bool {
        storedLength(typed) > maxUTF16Count
    }
}
