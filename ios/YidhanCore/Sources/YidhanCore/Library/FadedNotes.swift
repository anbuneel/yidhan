import Foundation

/// A note in the trash ("Faded notes" on the web), decrypted in memory. A locked note
/// (`note.decryptionFailed`) is shown with no title and can still be restored or deleted:
/// neither touches its ciphertext, and the web's faded view offers both for it too.
public struct FadedNote: Equatable, Sendable, Identifiable {
    public let note: LibraryNote
    public let deletedAt: Date

    public init(note: LibraryNote, deletedAt: Date) {
        self.note = note
        self.deletedAt = deletedAt
    }

    public var id: LowercaseUUID { note.id }
}

/// The trash's 30 days (`FADED_NOTES_RETENTION_DAYS` in `services/notes.ts`).
///
/// The web deletes expired trash from the client on load (`cleanupExpiredFadedNotes`).
/// iOS never does: a note past its 30 days is hidden here and left for the web, or the
/// server's cleanup job, to delete (plan, 172).
public enum FadedNoteRetention {
    public static let days = 30
    static let dayMilliseconds: Int64 = 24 * 60 * 60 * 1000

    /// The earliest `deletedAt`, in milliseconds, that is still shown. The web's cutoff is
    /// `setDate(getDate() - 30)` on the device's calendar; this is 30 whole days, which is
    /// the same except across a daylight saving change, by at most an hour.
    public static func cutoffMilliseconds(now: Date) -> Int64 {
        Int64((now.timeIntervalSince1970 * 1000).rounded(.down)) - Int64(days) * dayMilliseconds
    }

    /// Whether a note deleted at `deletedAt` (milliseconds) is past its 30 days. Expired
    /// notes are hidden; the web's cleanup deletes those strictly older than the cutoff.
    public static func isExpired(deletedAtMilliseconds: Int64, now: Date) -> Bool {
        deletedAtMilliseconds < cutoffMilliseconds(now: now)
    }

    /// `getDaysRemaining` in `FadedNoteCard.tsx`: calendar days from today to the day the
    /// note is deleted, on the reader's own calendar, never below zero.
    public static func daysRemaining(deletedAt: Date, now: Date, calendar: Calendar = .current) -> Int {
        let deadline = deletedAt.addingTimeInterval(TimeInterval(days) * 86_400)
        let from = calendar.startOfDay(for: now)
        let to = calendar.startOfDay(for: deadline)
        let difference = (to.timeIntervalSince(from) / 86_400).rounded()
        return max(0, Int(difference))
    }
}

/// The words of pin, delete and the trash, from the web (`NoteCard.tsx`,
/// `useNoteActions.tsx`, `useFadedNotes.ts`, `FadedNotesView.tsx`, `FadedNoteCard.tsx`,
/// `deletionCopy.ts`).
public enum NoteActionCopy {
    public static let pin = "Pin note"
    public static let unpin = "Unpin note"
    public static let delete = "Delete note"
    public static let noteActions = "Note actions"

    public static let movedToFaded = "Note moved to Faded notes"
    public static let undo = "Undo"
    public static let restored = "Note restored"
    public static let undoFailed = "Couldn't restore the note. It's still in Faded notes."

    public static let fadedTitle = "Faded notes"
    public static let fadedIntro = "Deleted notes stay here for 30 days. Restore one to move it back to your library."
    public static let fadedEmptyTitle = "No faded notes"
    public static let fadedEmptyBody = "Notes you delete stay here for 30 days."
    public static let restore = "Restore note"
    public static let deletePermanently = "Delete permanently"
    public static let deletePermanentlyQuestion = "Delete permanently?"
    public static let cannotBeUndone = "This can't be undone."
    public static let cancel = "Cancel"
    public static let deleteAll = "Delete all"
    public static let deleteAllQuestion = "Delete all faded notes?"
    public static func deleteAllMessage(count: Int) -> String {
        "\(count) note\(count == 1 ? "" : "s") will be deleted. This can't be undone."
    }
    public static let permanentlyDeleted = "Note permanently deleted"
    public static let allDeleted = "All faded notes deleted"
    public static let restoreFailed = "Failed to restore note"
    public static let deleteFailed = "Failed to delete note"
    public static let emptyFailed = "Failed to empty faded notes"
    public static let loadFailed = "Failed to load faded notes"

    /// iOS only: a note with two versions waits for the reader to choose one before it
    /// can be pinned, tagged, deleted or restored. The web has no such state on a card.
    public static let resolveFirst = "This note changed on two devices. Choose a version first."
    /// In Faded notes, where the versions cannot be opened.
    public static let restoreToChoose = "This note changed on two devices. Restore it to choose a version."
    /// iOS only: the action could not be saved on this device.
    /// iOS only: the open note was trashed on another device while this screen held
    /// unsaved words. The screen stays; its saves go to the note in Faded notes.
    public static let movedElsewhere = "This note was moved to Faded notes on another device. What you write here is saved there."
    /// iOS only: the open note was deleted on another device while this screen held
    /// unsaved words.
    public static let deletedElsewhere = "This note was deleted on another device."
    public static let notSaved = "That change was not saved. Try again."

    /// `getDeletionCountdown`.
    public static func countdown(daysRemaining: Int) -> String {
        if daysRemaining <= 0 { return "Deleted today" }
        if daysRemaining == 1 { return "Deleted tomorrow" }
        return "Deleted in \(daysRemaining) days"
    }
}
