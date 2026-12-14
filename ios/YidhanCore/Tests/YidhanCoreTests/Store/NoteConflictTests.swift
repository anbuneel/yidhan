import Foundation
import Testing
@testable import YidhanCore

// 168-4: the conflict preview, the copy's id and title, and the paragraph changes the
// conflict screen shows (`conflictPreview.ts`). Every key, title and body is made up.

@Suite("Note conflicts")
struct NoteConflictTests {
    static let user = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168a4")!
    static let note = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168b4")!

    static func key(_ seed: UInt8 = 3) -> MasterKey {
        try! MasterKey(bytes: (0..<64).map { UInt8($0) &+ seed })
    }

    static func fields(_ title: String, _ content: String, key: MasterKey = key()) throws -> StoredNoteFields {
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: title, content: content), noteId: note, userId: user, keys: key)
        return StoredNoteFields(title: "", content: "", encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash)
    }

    @Test func aPreviewOpensBothVersionsAndShowsOneThatWillNotOpenAsLocked() throws {
        let preview = try NoteConflictPreview.open(
            noteId: Self.note, userId: Self.user,
            local: try Self.fields("Fake mine", "<p>Fake mine</p>"),
            server: try Self.fields("Fake theirs", "<p>Fake theirs</p>", key: Self.key(9)),
            localEditedAt: 1, serverUpdatedAt: 2, keys: Self.key()
        )
        #expect(preview.local == .opened(title: "Fake mine", content: "<p>Fake mine</p>"))
        #expect(preview.server == .locked)
        #expect(!preview.allows(.local))
        #expect(preview.allows(.server))
        #expect(preview.allows(.both))
    }

    @Test func aPlaintextVersionFailsThePreviewClosed() throws {
        var plaintext = try Self.fields("Fake", "<p>Fake</p>")
        plaintext.title = "Fake plaintext"
        #expect(throws: PlaintextNoteError.self) {
            try NoteConflictPreview.open(noteId: Self.note, userId: Self.user, local: try Self.fields("Fake", "<p>Fake</p>"), server: plaintext, localEditedAt: 1, serverUpdatedAt: 2, keys: Self.key())
        }
    }

    @Test func aDeleteConflictAllowsAcceptingTheDeletionEvenWhenThisVersionIsLocked() throws {
        let preview = try NoteConflictPreview.open(
            noteId: Self.note, userId: Self.user, local: try Self.fields("Fake", "<p>Fake</p>", key: Self.key(9)),
            server: nil, localEditedAt: 1, serverUpdatedAt: nil, keys: Self.key()
        )
        #expect(preview.isDeleteConflict)
        #expect(preview.local == .locked)
        #expect(!preview.allows(.local))
        #expect(preview.allows(.server))
        #expect(!preview.allows(.both))
    }

    @Test func theCopyIdIsTheSameForOneVersionAndDiffersForAnother() {
        let a = NoteConflictCopy.copyId(sourceNoteId: Self.note, copiedCiphertext: "Y2lwaGVydGV4dC1h")
        #expect(a == NoteConflictCopy.copyId(sourceNoteId: Self.note, copiedCiphertext: "Y2lwaGVydGV4dC1h"))
        #expect(a != NoteConflictCopy.copyId(sourceNoteId: Self.note, copiedCiphertext: "Y2lwaGVydGV4dC1i"))
        #expect(a != Self.note)
        #expect(a.value == a.value.lowercased())
        #expect(Array(a.value)[14] == "8") // Version 8.
    }

    @Test func theCopyTitleFitsTwoHundredUnitsAndNeverEndsInHalfASurrogatePair() {
        #expect(NoteConflictCopy.title("Fake", suffix: NoteConflictCopy.conflictCopySuffix) == "Fake (conflict copy)")
        let long = NoteConflictCopy.title(String(repeating: "L", count: 200), suffix: NoteConflictCopy.conflictCopySuffix)
        #expect(long.utf16.count == 200)
        #expect(long.hasSuffix(" (conflict copy)"))
        // 184 units of room: 183 letters, then an emoji (two units) whose second half
        // the cut drops. The first half goes too.
        let cut = NoteConflictCopy.title(String(repeating: "a", count: 183) + "😀", suffix: NoteConflictCopy.conflictCopySuffix)
        #expect(cut == String(repeating: "a", count: 183) + " (conflict copy)")
        let fits = NoteConflictCopy.title(String(repeating: "a", count: 182) + "😀", suffix: NoteConflictCopy.conflictCopySuffix)
        #expect(fits == String(repeating: "a", count: 182) + "😀 (conflict copy)")
        #expect(NoteConflictCopy.title(String(repeating: "B", count: 200), suffix: NoteConflictCopy.keepBothSuffix).utf16.count == 200)
    }

    @Test func aCopyIsEncryptedUnderItsOwnIdAndRefusedWithAWipedKey() throws {
        let copyId = NoteConflictCopy.copyId(sourceNoteId: Self.note, copiedCiphertext: "Zg==")
        let write = try NoteConflictCopy.prepare(
            title: "Fake", content: "<p>Fake</p>", suffix: NoteConflictCopy.keepBothSuffix,
            copyId: copyId, userId: Self.user, keys: Self.key(), keysUserId: Self.user, now: Date(timeIntervalSince1970: 1)
        )
        #expect(write.noteId == copyId)
        #expect(write.isNewNote)
        let opened = try NoteCipher.decrypt(ciphertext: write.encrypted.ciphertext, iv: write.encrypted.iv, noteId: copyId, userId: Self.user, keys: Self.key())
        #expect(opened.title == "Fake (copy)")
        #expect(opened.content == "<p>Fake</p>")

        let wiped = Self.key()
        wiped.wipe()
        #expect(throws: NoteSaveError.locked) {
            try NoteConflictCopy.prepare(title: "Fake", content: "", suffix: "", copyId: copyId, userId: Self.user, keys: wiped, keysUserId: Self.user, now: Date())
        }
        #expect(throws: NoteSaveError.locked) {
            try NoteConflictCopy.prepare(title: "Fake", content: "", suffix: "", copyId: copyId, userId: Self.user, keys: Self.key(), keysUserId: Self.note, now: Date())
        }
    }

    // conflictPreview.ts: paragraphs, paragraphChanges, wordCount.
    @Test func paragraphChangesAndWordCountsMatchTheWeb() {
        let local = "<h1>Fake heading</h1><p>Same line</p><ul><li><p>Fake item</p></li></ul><p>Only here</p><p> </p>"
        let server = "<h1>Fake heading</h1><p>Same line</p><p>Only there</p>"
        #expect(ConflictText.paragraphs(local) == ["Fake heading", "Same line", "Fake item", "Only here"])
        let changes = ConflictText.changes(local: ConflictText.paragraphs(local), server: ConflictText.paragraphs(server))
        #expect(changes.removed == ["Only there"])
        #expect(changes.added == ["Fake item", "Only here"])
        #expect(ConflictText.wordCount(local) == 8)
        #expect(ConflictText.paragraphs("plain words") == ["plain words"])
        #expect(ConflictText.changes(local: ["a", "a"], server: ["a"]).added == ["a"])
    }
}

@Suite("Conflict screen copy")
struct ConflictScreenCopyTests {
    // ConflictModal.tsx wording, so the two apps say the same thing.
    @Test func theWordsMatchTheWebDialog() {
        #expect(ConflictScreenCopy.title == "This note changed on two devices")
        #expect(ConflictScreenCopy.header == "Choose which version to keep. You can also keep both.")
        #expect(ConflictScreenCopy.deletedHeader == "You edited this note here, but it was deleted on another device.")
        #expect(ConflictScreenCopy.keepBoth == "Keep both as separate notes")
        #expect(ConflictScreenCopy.keepCopyHelper == "A copy will be kept here while the deleted original stays gone.")
        #expect(ConflictScreenCopy.words(3) == "3 words")
        #expect(ConflictScreenCopy.preview("<h1>Fake</h1><p>Words here</p>") == "Fake Words here")
    }
}
