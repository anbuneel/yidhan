import Foundation
import Testing
@testable import YidhanCore

// The starter notes a new account gets (`STARTER_NOTES` in PassphraseSetup.tsx). The
// copy here must be the web's, byte for byte, and each goes through the save pipeline.

@Suite("Starter notes")
struct StarterNotesTests {
    private static let user = LowercaseUUID("0a0b0c0d-1111-4222-8333-00000000a5e1")!
    private static let other = LowercaseUUID("0a0b0c0d-1111-4222-8333-00000000a5e2")!
    private static func key() -> MasterKey { try! MasterKey(bytes: (0..<64).map { UInt8($0) &+ 9 }) }

    /// The `STARTER_NOTES` array literal in the web's setup screen.
    private static func webBlock() throws -> String {
        let source = try RepoFiles.text("src/components/PassphraseSetup.tsx")
        let start = try #require(source.range(of: "const STARTER_NOTES = ["))
        let end = try #require(source.range(of: "\n];", range: start.upperBound..<source.endIndex))
        return String(source[start.upperBound..<end.lowerBound])
    }

    /// The web's literal in the editor's stored form: no line breaks between blocks, and
    /// a `<p>` in each `<li>`, as Tiptap writes it on the first save.
    private static func storedForm(_ webHTML: String) -> String {
        webHTML
            .replacingOccurrences(of: "\n", with: "")
            .replacing(/<li>(.*?)<\/li>/) { "<li><p>\($0.1)</p></li>" }
    }

    @Test func theNotesAreTheWebsInTheSameOrderWithTheSamePins() throws {
        let block = try Self.webBlock()
        #expect(block.components(separatedBy: "title:").count - 1 == StarterNotes.notes.count)
        var cursor = block.startIndex
        for note in StarterNotes.notes {
            // In order: each note's title comes after the last one's.
            let title = try #require(block.range(of: "title: '\(note.title)',", range: cursor..<block.endIndex), "\(note.title) is not next on the web")
            let open = try #require(block.range(of: "content: `", range: title.upperBound..<block.endIndex))
            let close = try #require(block.range(of: "`,", range: open.upperBound..<block.endIndex))
            let web = String(block[open.upperBound..<close.lowerBound])
            #expect(Self.storedForm(web) == note.content, "\(note.title): the content differs from the web's")
            let pinned = try #require(block.range(of: "pinned: \(note.pinned),", range: close.upperBound..<block.endIndex), "\(note.title): the pin differs")
            cursor = pinned.upperBound
        }
        #expect(StarterNotes.notes.map(\.pinned) == [true, false])
    }

    // MARK: Should not fire

    @Test func keysForAnotherUserWriteNothing() {
        #expect(throws: NoteSaveError.locked) {
            try StarterNotes.writes(userId: Self.user, keys: Self.key(), keysUserId: Self.other, now: Date())
        }
    }

    @Test func aWipedKeyWritesNothing() {
        let key = Self.key()
        key.wipe()
        #expect(throws: NoteSaveError.locked) {
            try StarterNotes.writes(userId: Self.user, keys: key, keysUserId: Self.user, now: Date())
        }
    }

    // MARK: Should fire

    @Test func eachIsANewEncryptedNoteThatOpensToTheWebsWords() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let writes = try StarterNotes.writes(userId: Self.user, keys: Self.key(), keysUserId: Self.user, now: now)
        #expect(writes.count == 2)
        #expect(Set(writes.map(\.write.noteId)).count == 2)
        #expect(writes.map(\.pinned) == [true, false])
        #expect(writes.map { Int64(($0.write.savedAt.timeIntervalSince1970 * 1000).rounded(.down)) } == [1_800_000_000_000, 1_800_000_000_001])
        for (write, note) in zip(writes, StarterNotes.notes) {
            #expect(write.write.isNewNote)
            #expect(write.write.userId == Self.user)
            let fields = StoredNoteFields(
                title: "", content: "",
                encryptedPayload: write.write.encrypted.ciphertext, encryptionIv: write.write.encrypted.iv,
                encryptionVersion: write.write.encrypted.version, contentHash: write.write.encrypted.contentHash
            )
            let read = try NoteCipher.read(fields, noteId: write.write.noteId, userId: Self.user, keys: Self.key())
            #expect(read == .opened(title: note.title, content: note.content))
            // Not under another user's AAD.
            #expect(try NoteCipher.read(fields, noteId: write.write.noteId, userId: Self.other, keys: Self.key()) == .locked)
        }
    }

    /// Whole milliseconds apart, as the store keeps them, even when `now` sits on a
    /// millisecond boundary: a fractional step would round both down to the same time.
    @Test(arguments: [1_800_000_000.001, 1_800_000_000.0, 1_800_000_000.0005, 1_800_000_000.9999])
    func eachIsOneWholeMillisecondAfterTheLast(seconds: Double) throws {
        let writes = try StarterNotes.writes(userId: Self.user, keys: Self.key(), keysUserId: Self.user, now: Date(timeIntervalSince1970: seconds))
        // As `LocalNoteDatabase.milliseconds` stores them.
        let stored = writes.map { Int64(($0.write.savedAt.timeIntervalSince1970 * 1000).rounded(.down)) }
        #expect(stored.count == 2)
        #expect(stored[1] - stored[0] == 1, "\(stored)")
    }

    /// The phone's editor opens them for editing, byte for byte. The web's literal
    /// would open read-only.
    @Test func theEditorOpensThemForEditing() throws {
        for note in StarterNotes.notes {
            guard case .editable(let editable) = FidelityGate.open(note.content) else {
                Issue.record("\(note.title) opens read-only")
                continue
            }
            #expect(editable.storedHTML == note.content)
        }
        let web = try Self.webBlock()
        #expect(web.contains("<li>/h2 for a heading</li>"), "the web's literal changed form: look again at storedForm")
    }
}
