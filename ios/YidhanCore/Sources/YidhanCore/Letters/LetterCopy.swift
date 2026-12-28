import Foundation

/// The words of the "Share as letter" sheet. Most are the web's (`ShareModal.tsx`).
/// Where iOS behaves differently, the words say what iOS does. No message carries the
/// server's text, the token or the key.
public enum LetterCopy {
    public static let menuItem = "Share as letter"
    public static let title = "Share as letter"
    public static let intro = "Anyone with the full link can read this copy. They cannot edit it. The link holds the key, so Yidhan cannot read it. The link stops working when it expires or when you stop sharing."
    public static let expiresIn = "Link expires in"
    /// The live letter's expiry control, as the web labels it once the link is made.
    public static let liveExpiresIn = "Expires in"
    public static let includeTitle = "Include note title in link"
    public static let keyWarning = "Copy the whole link after you create it. The part after #k= is the key, and Yidhan does not keep it. Without that part, no one can open the shared note, and Yidhan cannot show the link again."
    public static let create = "Create share link"
    public static let creating = "Creating link..."
    public static let linkLabel = "Share link"
    public static let privacyTip = "The link shows the note as it was when you made it. Later edits do not appear. The key is the part after #k=. It never reaches Yidhan's server."
    public static let copy = "Copy"
    public static let copied = "Copied!"
    public static let share = "Share"
    public static let stopSharing = "Stop sharing"
    public static let stopping = "Stopping..."
    public static let makeNewLink = "Make a new link"
    public static let done = "Done"
    public static let tryAgain = "Try again"
    public static let alreadyShared = "This note is already shared. The full link was shown once, when you made it. Yidhan does not keep the key, so it cannot show the link again."
    public static let alreadySharedHow = "To get a link you can copy, make a new one. The old link will stop working."

    public static func days(_ expiry: LetterExpiry) -> String {
        expiry.days == 1 ? "1 day" : "\(expiry.days) days"
    }

    public static func expires(_ date: Date) -> String {
        "Expires: \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    /// The row's state, in one line. Nil when the note was never shared.
    public static func state(_ state: LetterState) -> String? {
        switch state {
        case .none: nil
        case .live(let ends): "Shared as a letter until \(ends.formatted(date: .abbreviated, time: .shortened))."
        case .revoked: "Sharing was stopped. The old link no longer works."
        case .expired(let ended?): "The last letter expired on \(ended.formatted(date: .abbreviated, time: .omitted)). Its link no longer works."
        case .expired(nil): "The last letter has expired. Its link no longer works."
        }
    }

    public static func refusal(_ refusal: LetterRefusal) -> String {
        switch refusal {
        case .notSynced: "This note has changes that have not synced yet. Sharing waits until they do."
        case .unsavedWords: "This note has words that are not saved yet. Save them, then share."
        case .notOnScreen: "This note changed on another device. Close it and open it again to see that version, then share."
        case .trashed: "This note is in the trash. Restore it to share it."
        case .conflict: "This note has two versions. Choose one before you share it."
        case .locked: "This note cannot be opened on this device, so it cannot be shared."
        case .missing: "This note is no longer here."
        case .otherUser: "This note belongs to another account."
        case .closed: "Unlock Yidhan to share this note."
        case .clientOutdated: "Update Yidhan before sharing a new letter. You can still stop sharing existing links."
        }
    }

    public static func problem(_ problem: LetterProblem) -> String {
        switch problem {
        case .offline: "Could not reach Yidhan. Check your connection and try again."
        case .sessionEnded: "Your session ended. Sign in again to share."
        case .couldNotLoad: "Could not load share status."
        case .couldNotCreate: "Failed to create share link."
        case .couldNotRevoke: "Could not stop sharing. Try again."
        case .clockAhead: "Yidhan could not make a 30-day link. Your phone's clock may be ahead. Check the date and time, or choose 7 days."
        case .couldNotChangeExpiry: "Failed to update expiration."
        case .clockAheadExpiry: "Yidhan could not set 30 days. Your phone's clock may be ahead. Check the date and time, or choose 7 days."
        case .changedElsewhere: "This letter changed on another device. Check it before you go on."
        }
    }

    public static func notice(_ notice: LetterNotice) -> String {
        switch notice {
        case .created: "Copy the whole link now. Yidhan cannot show it again."
        case .replaced: "The old link no longer works. Here is the new one."
        case .stopped: "Sharing stopped. The link no longer works."
        }
    }
}
