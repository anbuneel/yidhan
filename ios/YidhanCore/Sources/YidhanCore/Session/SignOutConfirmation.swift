import Foundation

/// What this phone holds for an account that the server does not, read before an
/// explicit sign-out. Sign-out deletes the local database and the kept drafts, so this
/// is what it would lose.
///
/// Read without the keys: nothing is decrypted. Counted by note, not by queue row.
public enum UnsentWork: Equatable, Sendable {
    /// Nothing unsent. Sign-out asks nothing.
    case nothing
    /// This many notes (one or more) have a queued write not yet confirmed, are in
    /// conflict, or have a kept draft.
    case notes(Int)
    /// No note, but queued tag changes not yet sent.
    case otherChanges
    /// The count could not be read: the file would not open, a read failed, or a folder
    /// could not be listed. Never read as nothing.
    case unknown

    /// Whether sign-out must ask first.
    public var needsConfirmation: Bool { self != .nothing }
}

/// The words of the sign-out confirmation. `DESIGN.md` voice: plain, no blame.
public enum SignOutCopy {
    public static let title = "Sign out of this phone?"
    public static let signOutAnyway = "Sign out anyway"
    public static let cancel = "Cancel"

    public static func message(for work: UnsentWork) -> String {
        switch work {
        case .notes(let count):
            let notes = count == 1 ? "1 note has changes" : "\(count) notes have changes"
            return "\(notes) that have not reached the server yet. They sync when this phone is online. Signing out deletes them from this phone, and they cannot be recovered."
        case .otherChanges:
            return "This phone has tag changes that have not reached the server yet. They sync when this phone is online. Signing out deletes them from this phone, and they cannot be recovered."
        case .unknown, .nothing:
            return "This phone may hold changes that have not reached the server yet. They sync when this phone is online. Signing out deletes them from this phone, and they cannot be recovered."
        }
    }
}
