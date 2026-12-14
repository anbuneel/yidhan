import Foundation
import Testing
@testable import YidhanCore

/// A store that keeps writes in memory, decrypts nothing, and can be told to fail.
final class RecordingNoteStore: NoteWriteStore {
    let userId: LowercaseUUID
    private(set) var writes: [NoteWrite] = []
    /// Throws this from the next `apply` calls while set.
    var failure: (any Error)?
    /// Runs inside `apply`, before it records. Tests wipe the key here.
    var duringApply: (() -> Void)?

    init(userId: LowercaseUUID) {
        self.userId = userId
    }

    func apply(_ write: NoteWrite) throws {
        duringApply?()
        if let failure { throw failure }
        writes.append(write)
    }

    struct DiskFull: Error {}
}

/// A scheduler the test fires by hand, by advancing a fake clock.
@MainActor
final class ManualScheduler: AutosaveScheduler {
    final class Timer: AutosaveTimer {
        let due: Duration
        let action: @MainActor () -> Void
        var cancelled = false
        init(due: Duration, action: @escaping @MainActor () -> Void) {
            self.due = due
            self.action = action
        }
        func cancel() { cancelled = true }
    }

    private(set) var now: Duration = .zero
    private var timers: [Timer] = []

    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> any AutosaveTimer {
        let timer = Timer(due: now + delay, action: action)
        timers.append(timer)
        return timer
    }

    /// Moves time on and fires every timer that falls due, in order.
    func advance(by duration: Duration) {
        let end = now + duration
        while let next = timers.filter({ !$0.cancelled && $0.due <= end }).min(by: { $0.due < $1.due }) {
            now = next.due
            next.cancelled = true
            next.action()
        }
        now = end
        timers.removeAll { $0.cancelled }
    }

    var liveTimerCount: Int { timers.filter { !$0.cancelled }.count }
}

enum StoreKit {
    static let userId = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000167a6")!
    static let otherUserId = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000167b6")!

    static func key(_ seed: UInt8 = 7) -> MasterKey {
        try! MasterKey(bytes: (0..<64).map { UInt8($0) &+ seed })
    }

    /// An editable stored note, as `NoteForEditing.open` would give for a row.
    static func existing(_ html: String, title: String = "Fake title", noteId: LowercaseUUID = LowercaseUUID(UUID()), userId: LowercaseUUID = StoreKit.userId) throws -> NoteForEditing {
        NoteForEditing(noteId: noteId, userId: userId, title: title, note: try EditorKit.note(html), isNew: false)
    }

    /// Opens `note` the way the app does: an editor session and an autosaver over `store`.
    @MainActor
    static func autosaver(
        _ note: NoteForEditing,
        store: any NoteWriteStore,
        keys: @escaping @MainActor () -> HeldKeys?,
        scheduler: ManualScheduler
    ) -> (NoteAutosaver, EditorSession) {
        let session = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let saver = NoteAutosaver(note: note, session: session, store: store, keys: keys, scheduler: scheduler, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        return (saver, session)
    }

    /// Types at the end of the note, as UIKit does, and tells the autosaver.
    @MainActor
    static func typeAtEnd(_ text: String, _ session: EditorSession, _ saver: NoteAutosaver) {
        EditorKit.type(text, at: session.engine.storage.length, in: session)
        saver.editorDidChange()
    }

    /// Deletes every character, as select-all then Backspace does.
    @MainActor
    static func deleteAll(_ session: EditorSession, _ saver: NoteAutosaver) {
        let engine = session.engine
        engine.storage.deleteCharacters(in: NSRange(location: 0, length: engine.storage.length))
        engine.normalize(NSRange(location: 0, length: 0))
        session.contentDidChange()
        saver.editorDidChange()
    }

    /// The text a write holds, decrypted with the test key.
    static func open(_ write: NoteWrite, key: MasterKey) throws -> (title: String, content: String) {
        try NoteCipher.decrypt(ciphertext: write.encrypted.ciphertext, iv: write.encrypted.iv, noteId: write.noteId, userId: write.userId, keys: key)
    }
}
