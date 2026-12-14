import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore

// Shared by the store tests. Every key, id and note text here is made up.

enum StoreTestKit {
    static let testUser = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000167a6")!
    static let otherUser = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000167b6")!
    static let testAccount = TestAccountSetting(userId: testUser)
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func key(_ seed: UInt8 = 7) -> MasterKey {
        try! MasterKey(bytes: (0..<64).map { UInt8($0) &+ seed })
    }

    /// A fresh, empty directory under the temporary folder. Removed by the caller.
    static func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("yidhan-store-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func open(_ directory: URL, user: LowercaseUUID = testUser, setting: TestAccountSetting = testAccount) throws -> LocalNoteDatabase {
        try LocalNoteDatabase.open(userId: user, testAccount: setting, directory: directory)
    }

    static func editable(_ html: String) -> EditableNote {
        guard case .editable(let note) = FidelityGate.open(html) else { fatalError("\(html) is not editable") }
        return note
    }

    static func existing(_ html: String, title: String = "Fake title", noteId: LowercaseUUID = LowercaseUUID(UUID()), user: LowercaseUUID = testUser) -> NoteForEditing {
        NoteForEditing(noteId: noteId, userId: user, title: title, note: editable(html), isNew: false)
    }

    static func write(
        _ title: String,
        _ html: String,
        for note: NoteForEditing,
        key: MasterKey,
        at date: Date = now,
        iv: Data? = nil
    ) throws -> NoteWrite {
        try NoteSavePipeline.prepare(title: title, html: html, for: note, keys: key, keysUserId: note.userId, now: date, iv: iv)
    }

    /// Stores `note` as a pull would have: a synced row, no queue entry.
    static func seed(_ note: NoteForEditing, html: String, in store: LocalNoteDatabase, key: MasterKey) throws {
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: note.title, content: html), noteId: note.noteId, userId: note.userId, keys: key)
        try store.insertSyncedNoteForDebug(noteId: note.noteId, encrypted: sealed, at: now)
    }

    /// Types at the end of the note, as UIKit does.
    @MainActor
    static func typeAtEnd(_ text: String, _ session: EditorSession) {
        let engine = session.engine
        let location = engine.storage.length
        let attributes = engine.typingAttributes(at: NSRange(location: location, length: 0))
        engine.storage.replaceCharacters(in: NSRange(location: location, length: 0), with: NSAttributedString(string: text, attributes: attributes))
        engine.normalize(NSRange(location: location, length: (text as NSString).length))
        session.contentDidChange()
    }

    static func decrypt(_ row: StoredNoteRow, key: MasterKey) throws -> (title: String, content: String) {
        try NoteCipher.decrypt(ciphertext: row.encryptedPayload, iv: row.encryptionIv, noteId: LowercaseUUID(row.id)!, userId: LowercaseUUID(row.userId)!, keys: key)
    }

    /// Every file under `directory`, as bytes.
    static func allFiles(under directory: URL) -> [(URL, Data)] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var out: [(URL, Data)] = []
        for case let url as URL in enumerator {
            if let data = try? Data(contentsOf: url) { out.append((url, data)) }
        }
        return out
    }

    /// Whether `data` holds `phrase` as UTF-8 or UTF-16 in either byte order.
    static func contains(_ data: Data, _ phrase: String) -> Bool {
        let forms = [Data(phrase.utf8), phrase.data(using: .utf16LittleEndian)!, phrase.data(using: .utf16BigEndian)!]
        return forms.contains { data.range(of: $0) != nil }
    }
}

/// A scheduler that never fires. Store tests flush by hand.
@MainActor
struct NeverScheduler: AutosaveScheduler {
    final class Timer: AutosaveTimer { func cancel() {} }
    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> any AutosaveTimer { Timer() }
}
