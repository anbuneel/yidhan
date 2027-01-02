import Foundation
import Testing
@testable import YidhanCore

/// The title rule, Copy, outside replacement and the screen's opening (167-5).
@Suite struct NoteScreenTests {
    // MARK: Title

    @Test func theTitleRuleUsesTheWebsLimitAndWording() {
        #expect(NoteTitleRule.maxUTF16Count == 200)
        #expect(NoteTitleRule.tooLongMessage == "Title must be less than 200 characters")
        #expect(NoteTitleRule.placeholder == "Add a title")
        #expect(NoteTitleRule.bodyPlaceholder == "Start writing.")
        #expect(NoteTitleRule.untitled == "Untitled")
        #expect(NoteTitleRule.storedTitle(String(repeating: "a", count: 200)) != nil)
        #expect(NoteTitleRule.storedTitle(String(repeating: "a", count: 201)) == nil)
        // UTF-16 code units, not characters: 100 emoji are 200 units, 101 are too many.
        #expect(NoteTitleRule.storedTitle(String(repeating: "😀", count: 100)) != nil)
        #expect(NoteTitleRule.isTooLong(String(repeating: "😀", count: 101)))
        // Spaces at the ends do not count.
        #expect(NoteTitleRule.storedTitle("  " + String(repeating: "a", count: 200) + "\n ") != nil)
    }

    @Test func aTitleIsPlainTextStoredAsTyped() {
        let typed = "  <b>bold</b> &amp; 👩‍💻 caf\u{E9} cafe\u{301}\nnext line \t"
        let stored = NoteTitleRule.storedTitle(typed)
        #expect(Array(stored!.utf8) == Array("<b>bold</b> &amp; 👩‍💻 caf\u{E9} cafe\u{301}\nnext line".utf8))
    }

    // MARK: The status line

    @Test func theStatusLineClaimsNothingWhileAWordIsComposed() {
        for state in [NoteAutosaver.State.idle, .saving, .savedLocally] {
            for confirmed in [true, false] {
                #expect(NoteSaveCopy.status(state, holdsUnsavedWords: false, isComposing: true, serverConfirmed: confirmed) == nil)
            }
        }
        // A failed save stays in sight.
        #expect(NoteSaveCopy.status(.failed(.writeFailed), holdsUnsavedWords: false, isComposing: true, serverConfirmed: true) == NoteSaveCopy.notSaved)
        // Once the word has ended, the line is back.
        #expect(NoteSaveCopy.status(.savedLocally, holdsUnsavedWords: false, isComposing: false, serverConfirmed: true) == NoteSaveCopy.synced)
        #expect(NoteSaveCopy.status(.savedLocally, holdsUnsavedWords: false, isComposing: false, serverConfirmed: false) == NoteSaveCopy.savedHere)
    }

    // MARK: Copy

    @Test func copyPutsTheTitleThenTheBody() throws {
        let note = try EditorKit.note("<h1>Head</h1><p>one<br>two</p><ul><li><p>a</p></li><li><p><strong>b</strong></p></li></ul><ol><li><p>x</p></li></ol><ol><li><p>y</p></li></ol><p></p>")
        #expect(NoteCopyText.text(title: "T &amp; <b>", document: note.document) == "T &amp; <b>\n\nHead\none\ntwo\n• a\n• b\n1. x\n1. y")
        #expect(NoteCopyText.text(title: "", document: EditableDocument(blocks: [])) == "Untitled\n\n")
    }

    @Test func copyKeepsUnicodeBytes() throws {
        let note = try EditorKit.note("<p>caf\u{E9} cafe\u{301}</p>")
        let text = NoteCopyText.text(title: "cafe\u{301}", document: note.document)
        #expect(Array(text.utf8) == Array("cafe\u{301}\n\ncaf\u{E9} cafe\u{301}".utf8))
    }

    // MARK: Replacement from outside

    @Test func aReplacementIsTheNewBaselineAndKeepsNothingOfTheOldText() throws {
        let session = try EditorKit.session("<p>mine</p>")
        EditorKit.type(" typed", at: 4, in: session)
        #expect(session.isChanged)
        let remote = try EditorKit.note("<h2>theirs</h2><ul><li><p>x</p></li></ul><p></p>")
        session.replaceDocument(with: remote)
        #expect(session.engine.string as String == "theirs\nx\n")
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
        // A list made after the replacement does not take a number the new note uses.
        #expect(session.engine.newListNumber() > 1)
        EditorKit.type("!", at: 6, in: session)
        #expect(session.takeSave() == "<h2>theirs!</h2><ul><li><p>x</p></li></ul><p></p>")
    }

    @Test func aReplacementDropsMarkedTextAndAPendingRule() throws {
        let driver = try EditorDriver("<p></p>")
        driver.typeKeys("a--")
        driver.session.markedRange = NSRange(location: 0, length: 1)
        driver.session.replaceDocument(with: try EditorKit.note("<p>new</p>"))
        #expect(driver.session.markedRange == nil)
        #expect(!driver.engine.canUndoSmartTypography(at: NSRange(location: 2, length: 0)))
    }

    // MARK: Opening for the screen

    static let noteId = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000167c5")!

    static func row(_ html: String, title: String = "Fake", key: MasterKey = StoreKit.key()) throws -> StoredNoteFields {
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: title, content: html), noteId: noteId, userId: StoreKit.userId, keys: key)
        return StoredNoteFields(title: "", content: "", encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash)
    }

    @Test func aNoteInsideTheSubsetOpensEditableOnlyWhenEditingIsOn() throws {
        let fields = try Self.row("<p>a</p>")
        guard case .editable(let note) = try NoteScreenOpening.open(fields, noteId: Self.noteId, userId: StoreKit.userId, keys: StoreKit.key(), mayEdit: true) else {
            Issue.record("not editable")
            return
        }
        #expect(note.title == "Fake")
        guard case .readOnly(let readOnly) = try NoteScreenOpening.open(fields, noteId: Self.noteId, userId: StoreKit.userId, keys: StoreKit.key(), mayEdit: false) else {
            Issue.record("editable with editing off")
            return
        }
        #expect(readOnly.why == .editingOff)
        #expect(readOnly.html == "<p>a</p>")
    }

    @Test func aNoteOutsideTheSubsetOpensReadOnlyWithItsReason() throws {
        let fields = try Self.row("<p><a href=\"javascript:alert(1)\">x</a></p>")
        guard case .readOnly(let note) = try NoteScreenOpening.open(fields, noteId: Self.noteId, userId: StoreKit.userId, keys: StoreKit.key(), mayEdit: true) else {
            Issue.record("not read-only")
            return
        }
        #expect(note.why == .outsideSubset(.link))
        #expect(NoteScreenCopy.reason(note.why) == "This note has a link the iPhone editor cannot keep.")
    }

    @Test func ciphertextThatWillNotOpenIsLocked() throws {
        let fields = try Self.row("<p>a</p>", key: StoreKit.key(9))
        guard case .locked = try NoteScreenOpening.open(fields, noteId: Self.noteId, userId: StoreKit.userId, keys: StoreKit.key(), mayEdit: true) else {
            Issue.record("not locked")
            return
        }
    }

    @Test func everyReadOnlyReasonHasPlainWords() {
        for reason in ReadOnlyReason.allCases {
            #expect(!NoteScreenCopy.reason(.outsideSubset(reason)).isEmpty)
        }
        #expect(NoteScreenCopy.editOnWeb == "Edit this note on the web")
    }
}
