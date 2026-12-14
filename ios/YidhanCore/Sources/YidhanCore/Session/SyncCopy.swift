import Foundation

/// The words the library and the note screen use for sync (168-5). The database text
/// is the web's `DatabaseUpdatePending`.
public enum SyncCopy {
    public static let newNote = "New note"
    /// A row whose last save has not reached the server yet.
    public static let pending = "Not synced yet"
    /// A row with two versions to choose between. Opening it opens the conflict screen.
    public static let conflict = "Changed on two devices"
    public static let databaseBehindTitle = "A database update is pending."
    public static let databaseBehindBody = "This version of Yidhan is newer than the database it syncs with, so it is holding off on writing anything until they match. Your notes are safe and unchanged."
    public static func databaseVersions(applied: Int, required: Int) -> String {
        "Database at version \(applied) · this version needs \(required)"
    }
    public static let checkAgain = "Check again"
}
