import Foundation

/// The notes a new account starts with (`STARTER_NOTES` in
/// `src/components/PassphraseSetup.tsx`). Same titles, same words, same order, and the
/// first is pinned. No tags.
///
/// One difference from the web, on purpose: the web stores its literal HTML, with line
/// breaks between blocks and bare text in each `<li>`. The phone's editor opens that
/// read-only ("not in the stored form"), so the welcome note that says "Edit or delete
/// this note" could not be edited here. These are stored in the form the web's editor
/// writes on its first save: no line breaks, and a `<p>` in each `<li>`. Both render the
/// same on the web.
///
/// They are ordinary notes: each one goes through `NoteSavePipeline` like any save, and
/// the store writes them with their queue entries (`LocalNoteDatabase.seedStarterNotes`).
/// `StarterNotesTests` fails when this copy and the web's differ.
public enum StarterNotes {
    public struct Note: Sendable, Equatable {
        public let title: String
        /// The HTML, in the editor's stored form.
        public let content: String
        public let pinned: Bool
    }

    /// One starter note, encrypted and ready for the store.
    public struct Write: Sendable {
        public let write: NoteWrite
        public let pinned: Bool
    }

    public static let notes: [Note] = [
        Note(
            title: "Welcome to Yidhan",
            content: "<p>Your note titles and content are encrypted on this device before they sync. We can\u{2019}t read them.</p>"
                + "<p>Keep your passphrase somewhere safe. If you lose it and have no recovery key, we can\u{2019}t get your notes back. You can make a recovery key in Settings, under Security, on the web.</p>"
                + "<p>Edit or delete this note whenever you like.</p>",
            pinned: true
        ),
        Note(
            title: "Things you can type",
            content: "<p>Type / in a note to format it:</p>"
                + "<ul><li><p>/h2 for a heading</p></li><li><p>/quote for a block quote</p></li><li><p>/todo for a checklist</p></li></ul>"
                + "<p>In search, try is:pinned, or put a phrase in quotes to match it exactly.</p>",
            pinned: false
        ),
    ]

    /// The starter notes, validated and encrypted under `keys` for `userId`, each a new
    /// note with its own id. The web writes them one after another, so each is one
    /// millisecond after the last: the newest is the last. The store keeps whole
    /// milliseconds, so the steps are whole milliseconds counted as integers. Each time
    /// sits half a millisecond into its millisecond, so rounding down cannot slip back.
    public static func writes(userId: LowercaseUUID, keys: MasterKey, keysUserId: LowercaseUUID, now: Date) throws(NoteSaveError) -> [Write] {
        let first = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
        var writes: [Write] = []
        for (index, note) in notes.enumerated() {
            let savedAt = Date(timeIntervalSince1970: (Double(first + Int64(index)) + 0.5) / 1000)
            let write = try NoteSavePipeline.prepare(
                title: note.title,
                html: note.content,
                for: .newNote(userId: userId),
                keys: keys,
                keysUserId: keysUserId,
                now: savedAt
            )
            writes.append(Write(write: write, pinned: note.pinned))
        }
        return writes
    }
}
