import Foundation
import Testing
@testable import YidhanCore

@Suite("Editing permission: the test-account setting")
struct EditingPermissionTests {
    let test = StoreKit.userId

    /// With the switch off, only the configured test account edits.
    @Test func switchOffOnlyTheConfiguredTestAccountMayEdit() {
        let setting = TestAccountSetting(userId: test).withSwitchOff
        #expect(EditingPermission.allowsEditing(userId: test, testAccount: setting))
        #expect(!EditingPermission.allowsEditing(userId: StoreKit.otherUserId, testAccount: setting))
        #expect(!EditingPermission.allowsEditing(userId: nil, testAccount: setting))
    }

    /// With the switch on, the setting no longer decides: every signed-in account edits,
    /// and no user still means no editing.
    @Test func switchOnEverySignedInAccountMayEditAndNobodyElse() {
        for setting in [TestAccountSetting(userId: test), .none] {
            #expect(EditingPermission.allowsEditing(userId: test, testAccount: setting))
            #expect(EditingPermission.allowsEditing(userId: StoreKit.otherUserId, testAccount: setting))
            #expect(!EditingPermission.allowsEditing(userId: nil, testAccount: setting))
        }
    }

    @Test func switchOffWithNoTestAccountNobodyMayEdit() {
        #expect(!EditingPermission.allowsEditing(userId: test, testAccount: TestAccountSetting.none.withSwitchOff))
        #expect(!EditingPermission.allowsEditing(userId: nil, testAccount: TestAccountSetting.none.withSwitchOff))
    }

    @Test func theSettingIsReadFromTheInfoDictionary() {
        let key = TestAccountSetting.infoDictionaryKey
        #expect(TestAccountSetting(infoDictionary: nil) == .none)
        #expect(TestAccountSetting(infoDictionary: [:]) == .none)
        #expect(TestAccountSetting(infoDictionary: [key: ""]) == .none)
        // A build setting that was never defined is left as written by some tools.
        #expect(TestAccountSetting(infoDictionary: [key: "$(YIDHAN_TEST_ACCOUNT_USER_ID)"]) == .none)
        #expect(TestAccountSetting(infoDictionary: [key: "not-a-uuid"]) == .none)
        #expect(TestAccountSetting(infoDictionary: [key: 42]) == .none)
        // Any letter case reads as the lowercase id, as the server writes it.
        let upper = TestAccountSetting(infoDictionary: [key: test.value.uppercased()])
        #expect(upper.userId == test)
        #expect(EditingPermission.allowsEditing(userId: test, testAccount: upper.withSwitchOff))
    }
}

@Suite("Save pipeline")
struct NoteSavePipelineTests {
    let key = StoreKit.key()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func encryptsWithTheNotesAAD() throws {
        let note = try StoreKit.existing("<p>a</p>")
        let write = try NoteSavePipeline.prepare(title: "  Title  ", html: "<p>body</p>", for: note, keys: key, keysUserId: StoreKit.userId, now: now)
        #expect(write.noteId == note.noteId)
        #expect(write.userId == StoreKit.userId)
        #expect(!write.isNewNote)
        #expect(write.savedAt == now)
        // Trimmed, as `validateNoteTitle` trims.
        #expect(try StoreKit.open(write, key: key) == ("Title", "<p>body</p>"))
        #expect(write.encrypted.contentHash == NoteCipher.contentHash(title: "Title", content: "<p>body</p>", hashKey: try key.hashKey))
        // Another note id does not open it.
        #expect(throws: NoteCipher.Failure.self) {
            try NoteCipher.decrypt(ciphertext: write.encrypted.ciphertext, iv: write.encrypted.iv, noteId: LowercaseUUID(UUID()), userId: StoreKit.userId, keys: key)
        }
    }

    /// A list edit (167-4) saves through the pipeline and reopens editable, byte for byte.
    @Test func aListEditRoundTripsThroughThePipelineAndTheGate() throws {
        let note = try StoreKit.existing("<p>Fake intro</p><ul><li><p>abcd</p></li><li><p>x</p></li></ul><p>end</p>")
        let session = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let engine = session.engine
        _ = engine.press(.returnKey, at: NSRange(location: 13, length: 0))
        let end = (engine.string as NSString).range(of: "end")
        engine.toggleList(.ordered, for: NSRange(location: end.location, length: 0))
        session.contentDidChange()
        let html = try #require(session.takeSave())
        #expect(html == "<p>Fake intro</p><ul><li><p>ab</p></li><li><p>cd</p></li><li><p>x</p></li></ul><ol><li><p>end</p></li></ol><p></p>")
        let write = try NoteSavePipeline.prepare(title: note.title, html: html, for: note, keys: key, keysUserId: StoreKit.userId, now: now)
        let row = StoredNoteFields(title: "", content: "", encryptedPayload: write.encrypted.ciphertext, encryptionIv: write.encrypted.iv, encryptionVersion: write.encrypted.version, contentHash: write.encrypted.contentHash)
        guard case .editable(let reopened) = try NoteForEditing.open(row, noteId: note.noteId, userId: StoreKit.userId, keys: key) else {
            Issue.record("the saved list edit did not reopen editable")
            return
        }
        #expect(Array(reopened.note.storedHTML.utf8) == Array(html.utf8))
    }

    @Test func refusesWhatTheWebRefuses() throws {
        let note = try StoreKit.existing("<p>a</p>")
        #expect(throws: NoteSaveError.titleTooLong) {
            try NoteSavePipeline.prepare(title: String(repeating: "😀", count: 101), html: "<p></p>", for: note, keys: key, keysUserId: StoreKit.userId, now: now)
        }
        #expect(throws: NoteSaveError.contentTooLong) {
            try NoteSavePipeline.prepare(title: "", html: String(repeating: "a", count: 500_001), for: note, keys: key, keysUserId: StoreKit.userId, now: now)
        }
        // At the limits, it saves.
        _ = try NoteSavePipeline.prepare(title: String(repeating: "😀", count: 100), html: String(repeating: "a", count: 500_000), for: note, keys: key, keysUserId: StoreKit.userId, now: now)
    }

    @Test func aWipedKeyOrAnotherUsersKeyIsLocked() throws {
        let note = try StoreKit.existing("<p>a</p>")
        #expect(throws: NoteSaveError.locked) {
            try NoteSavePipeline.prepare(title: "", html: "<p></p>", for: note, keys: key, keysUserId: StoreKit.otherUserId, now: now)
        }
        let wiped = StoreKit.key()
        wiped.wipe()
        #expect(throws: NoteSaveError.locked) {
            try NoteSavePipeline.prepare(title: "", html: "<p></p>", for: note, keys: wiped, keysUserId: StoreKit.userId, now: now)
        }
    }

    @Test func blankIsTheWebsBlank() {
        #expect(NoteSavePipeline.isBlank(title: "", html: ""))
        #expect(NoteSavePipeline.isBlank(title: "  ", html: "<p></p>"))
        #expect(NoteSavePipeline.isBlank(title: "", html: "<p></p><p> </p>\n<p><br></p><p><br/></p><p><br /></p>"))
        #expect(!NoteSavePipeline.isBlank(title: "t", html: "<p></p>"))
        #expect(!NoteSavePipeline.isBlank(title: "", html: "<p>a</p>"))
        #expect(!NoteSavePipeline.isBlank(title: "", html: "<h1></h1>"))
        #expect(!NoteSavePipeline.isBlank(title: "", html: "<ul><li><p></p></li></ul>"))
        #expect(!NoteSavePipeline.isBlank(title: "", html: "<hr>"))
    }
}

@Suite("Opening a stored note for editing")
struct NoteForEditingTests {
    let key = StoreKit.key()

    func row(title: String, content: String, noteId: LowercaseUUID) throws -> StoredNoteFields {
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: title, content: content), noteId: noteId, userId: StoreKit.userId, keys: key)
        return StoredNoteFields(title: "", content: "", encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash)
    }

    @Test func anEditableNoteOpensWithItsTitle() throws {
        let id = LowercaseUUID(UUID())
        guard case .editable(let note) = try NoteForEditing.open(row(title: "T", content: "<p>a</p>", noteId: id), noteId: id, userId: StoreKit.userId, keys: key) else {
            Issue.record("not editable")
            return
        }
        #expect(note.title == "T")
        #expect(note.note.storedHTML == "<p>a</p>")
        #expect(!note.isNew)
    }

    @Test func aNoteTheGateRefusesIsReadOnly() throws {
        let id = LowercaseUUID(UUID())
        for html in ["<ul data-type=\"taskList\"><li><p>x</p></li></ul>", "<p style=\"text-align:center;\">x</p>", "<p><a href=\"https://a.example\">x</a></p>", "<p><mark class=\"x\">x</mark></p>", "<ul><li><p>a</p><blockquote><ul><li><p>b</p></li></ul></blockquote></li></ul>"] {
            let opening = try NoteForEditing.open(row(title: "", content: html, noteId: id), noteId: id, userId: StoreKit.userId, keys: key)
            guard case .readOnly = opening else {
                Issue.record("\(html) opened for editing")
                continue
            }
        }
    }

    @Test func ciphertextThatDoesNotOpenIsLockedNotEmpty() throws {
        let id = LowercaseUUID(UUID())
        var fields = try row(title: "T", content: "<p>a</p>", noteId: id)
        // Another note's AAD.
        guard case .locked = try NoteForEditing.open(fields, noteId: LowercaseUUID(UUID()), userId: StoreKit.userId, keys: key) else {
            Issue.record("opened under another id")
            return
        }
        // Another key.
        guard case .locked = try NoteForEditing.open(fields, noteId: id, userId: StoreKit.userId, keys: StoreKit.key(99)) else {
            Issue.record("opened under another key")
            return
        }
        // A wiped key.
        let wiped = StoreKit.key()
        wiped.wipe()
        guard case .locked = try NoteForEditing.open(fields, noteId: id, userId: StoreKit.userId, keys: wiped) else {
            Issue.record("opened under a wiped key")
            return
        }
        // Damaged bytes.
        fields.encryptedPayload = "AAAA" + (fields.encryptedPayload ?? "").dropFirst(4)
        guard case .locked = try NoteForEditing.open(fields, noteId: id, userId: StoreKit.userId, keys: key) else {
            Issue.record("opened damaged ciphertext")
            return
        }
    }

    @Test func aPlaintextRowThrows() {
        let id = LowercaseUUID(UUID())
        #expect(throws: PlaintextNoteError.self) {
            try NoteForEditing.open(StoredNoteFields(title: "plain", content: "<p>plain</p>"), noteId: id, userId: StoreKit.userId, keys: key)
        }
    }
}
