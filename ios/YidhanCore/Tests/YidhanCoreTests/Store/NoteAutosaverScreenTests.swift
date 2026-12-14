import Foundation
import Testing
@testable import YidhanCore

// The title field, failed saves and note switches as the note screen drives them (167-5).
// The cases where a save must not happen, or must not lose words, come first.

@MainActor
@Suite("Autosave: the title field and failed saves")
struct AutosaveScreenTests {
    let key = StoreKit.key()
    let scheduler = ManualScheduler()

    func keys() -> HeldKeys? { HeldKeys(keys: key, userId: StoreKit.userId) }

    // MARK: Words are never lost

    @Test func aFailedSaveKeepsEveryCharacterAndRetrySavesTheNewerText() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>caf\u{E9}</p>", title: "T"), store: store, keys: keys, scheduler: scheduler)
        store.failure = RecordingNoteStore.DiskFull()
        StoreKit.typeAtEnd(" cafe\u{301} 👩‍💻", session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(saver.state == .failed(.writeFailed))
        let afterFirst = EditorKit.saved(session)
        #expect(Array(afterFirst.utf8) == Array("<p>caf\u{E9} cafe\u{301} 👩‍💻</p>".utf8))

        // More typing, then Retry while the store still fails: the newer text is kept.
        StoreKit.typeAtEnd(" more", session, saver)
        #expect(!saver.retry())
        #expect(saver.state == .failed(.writeFailed))
        #expect(saver.holdsUnsavedWords)
        #expect(EditorKit.saved(session) == "<p>caf\u{E9} cafe\u{301} 👩‍💻 more</p>")

        // Retry once the store works: it writes the text on screen now.
        StoreKit.typeAtEnd(" last", session, saver)
        store.failure = nil
        #expect(saver.retry())
        #expect(store.writes.count == 1)
        let written = try StoreKit.open(store.writes[0], key: key)
        #expect(Array(written.content.utf8) == Array("<p>caf\u{E9} cafe\u{301} 👩‍💻 more last</p>".utf8))
        #expect(written.title == "T")
        #expect(!saver.holdsUnsavedWords)
    }

    @Test func aLockDuringAFailedSaveNeverWritesABlankNoteOverWords() throws {
        var held: HeldKeys? = HeldKeys(keys: key, userId: StoreKit.userId)
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>words</p>", title: ""), store: store, keys: { held }, scheduler: scheduler)
        store.failure = RecordingNoteStore.DiskFull()
        StoreKit.typeAtEnd(" more", session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(saver.state == .failed(.writeFailed))
        // The writer clears the note, then the vault locks before the debounce.
        StoreKit.deleteAll(session, saver)
        store.failure = nil
        #expect(saver.flush(.lock))
        held = nil
        #expect(store.writes.isEmpty)
        // With the key gone nothing is written either, and the state says why.
        StoreKit.typeAtEnd("x", session, saver)
        #expect(!saver.flush(.lock))
        #expect(saver.state == .failed(.locked))
        #expect(store.writes.isEmpty)
    }

    @Test func aTitleOnlyNoteAndABodyOnlyNoteKeepTheirWordsOnTheWayOut() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        // Title only: the title is cleared and the body is empty.
        let (titleSaver, _) = StoreKit.autosaver(try StoreKit.existing("<p></p>", title: "Only a title"), store: store, keys: keys, scheduler: scheduler)
        titleSaver.title = ""
        #expect(titleSaver.close())
        // Body only: the body is cleared and there is no title.
        let (bodySaver, bodySession) = StoreKit.autosaver(try StoreKit.existing("<p>only a body</p>", title: ""), store: store, keys: keys, scheduler: scheduler)
        StoreKit.deleteAll(bodySession, bodySaver)
        #expect(bodySaver.close())
        #expect(store.writes.isEmpty)
    }

    @Test func aSwitchSavesEachNotesTextWithItsOwnTitle() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let first = try StoreKit.existing("<p>first</p>", title: "Title A")
        let second = try StoreKit.existing("<p>second</p>", title: "Title B")
        let (saverA, sessionA) = StoreKit.autosaver(first, store: store, keys: keys, scheduler: scheduler)
        saverA.title = "Title A, edited"
        StoreKit.typeAtEnd(" in A", sessionA, saverA)
        // B opens while A's debounce waits; B's title is typed before A closes.
        let (saverB, sessionB) = StoreKit.autosaver(second, store: store, keys: keys, scheduler: scheduler)
        saverB.title = "Title B, edited"
        StoreKit.typeAtEnd(" in B", sessionB, saverB)
        saverA.close()
        scheduler.advance(by: .seconds(1))
        let toA = try StoreKit.open(try #require(store.writes.first { $0.noteId == first.noteId }), key: key)
        let toB = try StoreKit.open(try #require(store.writes.first { $0.noteId == second.noteId }), key: key)
        #expect(toA == ("Title A, edited", "<p>first in A</p>"))
        #expect(toB == ("Title B, edited", "<p>second in B</p>"))
    }

    // MARK: The title

    @Test func theTitleIsStoredAsTheRuleSaysByteForByte() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, _) = StoreKit.autosaver(try StoreKit.existing("<p>body</p>", title: ""), store: store, keys: keys, scheduler: scheduler)
        saver.title = "  <b>bold</b> &amp; 👩‍💻 caf\u{E9} cafe\u{301}\nsecond line  "
        scheduler.advance(by: .seconds(1))
        let written = try StoreKit.open(try #require(store.writes.first), key: key)
        #expect(Array(written.title.utf8) == Array("<b>bold</b> &amp; 👩‍💻 caf\u{E9} cafe\u{301}\nsecond line".utf8))
        #expect(written.content == "<p>body</p>")
    }

    @Test func aComposedToDecomposedTitleIsAChange() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, _) = StoreKit.autosaver(try StoreKit.existing("<p>body</p>", title: "caf\u{E9}"), store: store, keys: keys, scheduler: scheduler)
        saver.title = "cafe\u{301}"
        #expect(saver.holdsUnsavedWords)
        scheduler.advance(by: .seconds(1))
        let written = try StoreKit.open(try #require(store.writes.first), key: key)
        #expect(Array(written.title.utf8) == Array("cafe\u{301}".utf8))
    }

    /// The web encrypts title and body together and refuses the save before writing
    /// (`validateNoteTitle` in `createEncryptedNote` / `updateEncryptedNote`), so a title
    /// over the limit stops the body too. A shorter title then saves both.
    @Test func aTitleOverTheLimitHoldsBackTheBodyUntilItIsShorter() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>", title: "ok"), store: store, keys: keys, scheduler: scheduler)
        saver.title = String(repeating: "t", count: 201)
        StoreKit.typeAtEnd("b", session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(saver.state == .failed(.titleTooLong))
        #expect(store.writes.isEmpty)
        #expect(EditorKit.saved(session) == "<p>ab</p>")

        saver.title = String(repeating: "t", count: 200)
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.count == 1)
        #expect(try StoreKit.open(store.writes[0], key: key) == (String(repeating: "t", count: 200), "<p>ab</p>"))
    }

    // MARK: Paste reaches the store

    @Test func aPasteIsSavedLikeAnyEdit() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>ab</p>"), store: store, keys: keys, scheduler: scheduler)
        session.engine.paste(.html(#"<h2>T</h2><p><a href="javascript:x()">x</a> <b>y</b></p>"#), replacing: NSRange(location: 1, length: 0))
        session.contentDidChange()
        saver.editorDidChange()
        scheduler.advance(by: .seconds(1))
        #expect(try StoreKit.open(try #require(store.writes.first), key: key).content == "<p>aT</p><p>x <strong>y</strong>b</p>")
    }
}
