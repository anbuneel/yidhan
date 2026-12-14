import Foundation

/// The words for kept drafts (issue 353): the library's notice, its review sheet, and
/// the note screen's offer.
public enum KeptDraftCopy {
    public static let noticeTitle = "Unsaved words were kept"
    public static func noticeBody(count: Int) -> String {
        count == 1
            ? "One note had words that could not be saved before the app locked. They are kept on this iPhone, encrypted."
            : "\(count) notes had words that could not be saved before the app locked. They are kept on this iPhone, encrypted."
    }
    public static let review = "Review"
    public static let lostTitle = "Some words could not be kept"
    public static let lostBody = "Words from the last session could not be saved or kept before the app locked."
    public static let lostDismiss = "OK"

    public static let sheetTitle = "Kept words"
    public static let done = "Done"
    public static let untitled = "Untitled note"
    public static let unreadableTitle = "Kept words that cannot be opened"

    public static let offerTitle = "Words kept from before the lock"
    public static let restore = "Restore"
    public static let copy = "Copy"
    public static let copied = "Copied"
    public static let open = "Open note"
    public static let discard = "Discard"
    public static let discardTitle = "Discard these words?"
    public static let discardMessage = "They are not saved anywhere else. This cannot be undone."
    public static let keep = "Keep"
    public static let unsavedOnScreen = "This screen has words that are not saved yet. Restore would replace them. Copy the kept words instead."

    /// What the reader can do with a draft, given where its note stands.
    public static func standing(_ standing: KeptDraftStanding) -> String {
        switch standing {
        case .restorable: "Restore puts them in the editor in place of what is shown."
        case .newNote: "This note was never saved. Restore makes it."
        case .gone: "Its note is no longer here. You can copy the words."
        case .inTrash: "Its note is in Faded notes. Restore the note first, or copy the words."
        case .inConflict: "Its note changed on two devices. Choose a version first, or copy the words."
        case .locked: "Its note cannot be opened with this key. You can copy the words."
        case .readOnly: "This note can only be edited on the web. You can copy the words."
        case .editingOff: "Editing is off for now. You can copy the words."
        case .changedHere: "The note changed on this iPhone after these words were kept. Copy them to keep both."
        case .unreadable: "These words cannot be opened with this key. Discard them, or sign out to remove them."
        }
    }
}

/// Where a kept draft's note stands now, and so whether Restore is offered.
public enum KeptDraftStanding: Equatable, Sendable {
    /// The note opens in the editor, and its stored version is the one the draft was
    /// based on, or a synced version from another device (the save then records a
    /// conflict).
    case restorable
    /// The note was never saved. Restore makes it, under the same id.
    case newNote
    /// The note is not here any more.
    case gone
    case inTrash
    case inConflict
    /// Its ciphertext does not open. Never saved over.
    case locked
    /// The editor cannot keep the note, or the draft, byte for byte.
    case readOnly
    /// Editing is off: the database is behind.
    case editingOff
    /// The note changed on this device since the draft was kept. Restoring would
    /// replace those words, so it is not offered.
    case changedHere
    /// The file does not open with this key.
    case unreadable

    public var mayRestore: Bool { self == .restorable || self == .newNote }
}
