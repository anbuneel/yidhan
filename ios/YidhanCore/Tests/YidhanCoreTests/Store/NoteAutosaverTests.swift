import Foundation
import Testing
@testable import YidhanCore

// Autosave over a recording store. The cases where a save must not happen come first.

@MainActor
@Suite("Autosave: where it must not write")
struct AutosaveShouldNotFireTests {
    let key = StoreKit.key()
    let scheduler = ManualScheduler()

    func keys() -> HeldKeys? { HeldKeys(keys: key, userId: StoreKit.userId) }

    @Test func anUneditedNoteIsNeverWritten() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<h1>Plan</h1><ul><li><p>one</p></li></ul>"), store: store, keys: keys, scheduler: scheduler)
        // A caret move, a selection, a mark with nothing typed: none changes the document.
        session.engine.toggleMark(.bold, at: NSRange(location: 2, length: 0))
        scheduler.advance(by: .seconds(30))
        #expect(saver.flush(.background))
        #expect(saver.flush(.lock))
        #expect(saver.close())
        #expect(store.writes.isEmpty)
        #expect(saver.state == .idle)
        #expect(!saver.holdsUnsavedWords)
    }

    @Test func aBlankEditorNeverReplacesWordsOnTheWayOut() throws {
        for reason in [NoteAutosaver.Reason.close, .background, .lock] {
            let store = RecordingNoteStore(userId: StoreKit.userId)
            let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>words</p>", title: ""), store: store, keys: keys, scheduler: scheduler)
            StoreKit.deleteAll(session, saver)
            #expect(saver.flush(reason))
            #expect(store.writes.isEmpty, "\(reason)")
        }
    }

    @Test func aBlankBodyWithATitleLeftIsNotBlank() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>words</p>", title: "Kept title"), store: store, keys: keys, scheduler: scheduler)
        StoreKit.deleteAll(session, saver)
        saver.close()
        #expect(store.writes.count == 1)
        #expect(try StoreKit.open(store.writes[0], key: key) == ("Kept title", "<p></p>"))
    }

    @Test func aNewEmptyNoteMaySaveAsEmpty() throws {
        // The blank rule guards words already stored. A new note has none, so a blank
        // save of it goes through: here a title of spaces, which trims to empty.
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, _) = StoreKit.autosaver(.newNote(userId: StoreKit.userId), store: store, keys: keys, scheduler: scheduler)
        saver.title = "   "
        saver.close()
        #expect(store.writes.count == 1)
        #expect(store.writes[0].isNewNote)
        #expect(try StoreKit.open(store.writes[0], key: key) == ("", ""))
    }

    @Test func aNewNoteTypedInAndClearedIsUnchanged() {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(.newNote(userId: StoreKit.userId), store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd("x", session, saver)
        StoreKit.deleteAll(session, saver)
        scheduler.advance(by: .seconds(30))
        saver.close()
        #expect(store.writes.isEmpty)
        #expect(saver.state == .idle)
    }

    @Test func aNewNoteNobodyTypedInIsNotWritten() {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, _) = StoreKit.autosaver(.newNote(userId: StoreKit.userId), store: store, keys: keys, scheduler: scheduler)
        saver.close()
        #expect(store.writes.isEmpty)
    }

    @Test func textGoesToTheNoteItWasTypedInAfterASwitch() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let first = try StoreKit.existing("<p>first</p>")
        let second = try StoreKit.existing("<p>second</p>")
        let (saverA, sessionA) = StoreKit.autosaver(first, store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd(" typed in A", sessionA, saverA)
        // The switch: B opens while A's debounce is still waiting, and its own edit lands.
        let (saverB, sessionB) = StoreKit.autosaver(second, store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd(" typed in B", sessionB, saverB)
        saverA.close()
        scheduler.advance(by: .seconds(1))

        #expect(store.writes.count == 2)
        let toA = try #require(store.writes.first { $0.noteId == first.noteId })
        let toB = try #require(store.writes.first { $0.noteId == second.noteId })
        #expect(try StoreKit.open(toA, key: key).content == "<p>first typed in A</p>")
        #expect(try StoreKit.open(toB, key: key).content == "<p>second typed in B</p>")
    }

    @Test func noSaveRunsWithAWipedKeyAndTheWordsStay() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd("b", session, saver)
        key.wipe()
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.isEmpty)
        #expect(saver.state == .failed(.locked))
        #expect(saver.holdsUnsavedWords)
        #expect(EditorKit.saved(session) == "<p>ab</p>")
    }

    @Test func noSaveRunsWhenTheKeysAreGone() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: { nil }, scheduler: scheduler)
        StoreKit.typeAtEnd("b", session, saver)
        #expect(!saver.flush(.background))
        #expect(store.writes.isEmpty)
        #expect(saver.state == .failed(.locked))
    }

    @Test func anotherUsersKeyNeverEncryptsThisNote() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let other = HeldKeys(keys: StoreKit.key(9), userId: StoreKit.otherUserId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: { other }, scheduler: scheduler)
        StoreKit.typeAtEnd("b", session, saver)
        saver.flush(.close)
        #expect(store.writes.isEmpty)
        #expect(saver.state == .failed(.locked))
    }

    @Test func anotherUsersStoreGetsNothing() throws {
        let store = RecordingNoteStore(userId: StoreKit.otherUserId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd("b", session, saver)
        saver.flush(.close)
        #expect(store.writes.isEmpty)
        #expect(saver.state == .failed(.wrongStore))
    }

    @Test func editsAfterCloseAreIgnored() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        saver.close()
        StoreKit.typeAtEnd("b", session, saver)
        scheduler.advance(by: .seconds(30))
        #expect(store.writes.isEmpty)
        #expect(scheduler.liveTimerCount == 0)
    }

    @Test func aTitleOverTheLimitFailsAndIsNotWritten() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, _) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        saver.title = String(repeating: "é", count: 201)
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.isEmpty)
        #expect(saver.state == .failed(.titleTooLong))
    }

    @Test func aBodyOverTheLimitFailsAndIsNotWritten() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd(String(repeating: "x", count: NoteValidation.maxContentUTF16Count), session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.isEmpty)
        #expect(saver.state == .failed(.contentTooLong))
        #expect(saver.holdsUnsavedWords)
    }
}

@MainActor
@Suite("Autosave: timing and retries")
struct AutosaveTimingTests {
    let key = StoreKit.key()
    let scheduler = ManualScheduler()

    func keys() -> HeldKeys? { HeldKeys(keys: key, userId: StoreKit.userId) }

    @Test func savesEightHundredMillisecondsAfterTheLastEdit() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd("b", session, saver)
        scheduler.advance(by: .milliseconds(500))
        StoreKit.typeAtEnd("c", session, saver)
        scheduler.advance(by: .milliseconds(799))
        #expect(store.writes.isEmpty)
        scheduler.advance(by: .milliseconds(1))
        #expect(store.writes.count == 1)
        #expect(try StoreKit.open(store.writes[0], key: key).content == "<p>abc</p>")
        #expect(saver.state == .savedLocally)
        #expect(!saver.holdsUnsavedWords)
    }

    @Test func steadyTypingStillSavesEveryTenSeconds() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        for _ in 0..<25 {
            StoreKit.typeAtEnd("x", session, saver)
            scheduler.advance(by: .milliseconds(500))
        }
        // 12.5 s of typing every half second: the debounce never fired, the checkpoint did.
        #expect(store.writes.count == 1)
    }

    @Test func aTitleChangeAloneSavesTheStoredBody() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, _) = StoreKit.autosaver(try StoreKit.existing("<h2>Head</h2>", title: "Old"), store: store, keys: keys, scheduler: scheduler)
        saver.title = "New"
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.count == 1)
        #expect(try StoreKit.open(store.writes[0], key: key) == ("New", "<h2>Head</h2>"))
    }

    @Test func aFailedWriteKeepsTheWordsAndARetryWritesOnce() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        store.failure = RecordingNoteStore.DiskFull()
        StoreKit.typeAtEnd("b", session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(saver.state == .failed(.writeFailed))
        #expect(saver.holdsUnsavedWords)
        #expect(EditorKit.saved(session) == "<p>ab</p>")

        store.failure = nil
        #expect(saver.retry())
        #expect(saver.retry())
        saver.close()
        #expect(store.writes.count == 1)
        #expect(try StoreKit.open(store.writes[0], key: key).content == "<p>ab</p>")
        #expect(saver.state == .savedLocally)
    }

    @Test func wordsTypedAfterAFailureAreInTheRetry() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: keys, scheduler: scheduler)
        store.failure = RecordingNoteStore.DiskFull()
        StoreKit.typeAtEnd("b", session, saver)
        scheduler.advance(by: .seconds(1))
        store.failure = nil
        StoreKit.typeAtEnd("c", session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.count == 1)
        #expect(try StoreKit.open(store.writes[0], key: key).content == "<p>abc</p>")
    }

    @Test func aDeliberateClearIsSavedByTheDebounce() throws {
        // The web saves a cleared note while the writer stays on it; only the leave save
        // refuses a blank draft.
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>words</p>", title: ""), store: store, keys: keys, scheduler: scheduler)
        StoreKit.deleteAll(session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.count == 1)
        #expect(try StoreKit.open(store.writes[0], key: key).content == "<p></p>")
    }

    @Test func aNewNoteCreatesOnceThenUpdates() throws {
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(.newNote(userId: StoreKit.userId), store: store, keys: keys, scheduler: scheduler)
        StoreKit.typeAtEnd("a", session, saver)
        scheduler.advance(by: .seconds(1))
        StoreKit.typeAtEnd("b", session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.map(\.isNewNote) == [true, false])
        #expect(Set(store.writes.map(\.noteId)).count == 1)
    }
}

@MainActor
@Suite("Autosave: lock, auto-lock and sign-out")
struct AutosaveLockTests {
    let scheduler = ManualScheduler()

    @Test func lockFlushesBeforeTheKeyIsWiped() throws {
        let holder = VaultKeyHolder()
        let key = StoreKit.key()
        holder.hold(key, for: StoreKit.userId)
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: { holder.heldKeys }, scheduler: scheduler)
        let observation = holder.observeWillClear { [weak saver] in saver?.flush(.lock) }
        StoreKit.typeAtEnd("b", session, saver)

        holder.clear()

        #expect(store.writes.count == 1)
        #expect(key.isWiped)
        #expect(saver.state == .savedLocally)
        // After the wipe, nothing more is written: an edit fails as locked.
        StoreKit.typeAtEnd("c", session, saver)
        scheduler.advance(by: .seconds(1))
        #expect(store.writes.count == 1)
        #expect(saver.state == .failed(.locked))
        observation.cancel()
    }

    @Test func aLockWithNothingEditedWritesNothing() throws {
        let holder = VaultKeyHolder()
        holder.hold(StoreKit.key(), for: StoreKit.userId)
        let store = RecordingNoteStore(userId: StoreKit.userId)
        let (saver, _) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: { holder.heldKeys }, scheduler: scheduler)
        let observation = holder.observeWillClear { [weak saver] in saver?.flush(.lock) }
        holder.clear()
        #expect(store.writes.isEmpty)
        observation.cancel()
    }

    @Test func aCancelledObservationDoesNotRun() {
        let holder = VaultKeyHolder()
        holder.hold(StoreKit.key(), for: StoreKit.userId)
        var runs = 0
        let observation = holder.observeWillClear { runs += 1 }
        observation.cancel()
        holder.clear()
        #expect(runs == 0)
    }

    @Test func clearWithNoKeyRunsNoFlush() {
        let holder = VaultKeyHolder()
        var runs = 0
        let observation = holder.observeWillClear { runs += 1 }
        holder.clear()
        #expect(runs == 0)
        observation.cancel()
    }

    @Test func aWipeDuringTheWriteLeavesTheWholeSaveOrNone() throws {
        // The store wipes the key while it writes, as a lock on another thread would.
        // Encryption finished before the write began, so the row is whole ciphertext.
        let key = StoreKit.key()
        let store = RecordingNoteStore(userId: StoreKit.userId)
        store.duringApply = { key.wipe() }
        let (saver, session) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: store, keys: { HeldKeys(keys: key, userId: StoreKit.userId) }, scheduler: scheduler)
        StoreKit.typeAtEnd("b", session, saver)
        saver.flush(.lock)
        #expect(store.writes.count == 1)
        let reader = StoreKit.key()
        #expect(try StoreKit.open(store.writes[0], key: reader).content == "<p>ab</p>")

        // The same wipe, with a write that then fails: nothing recorded, words kept.
        let failing = RecordingNoteStore(userId: StoreKit.userId)
        let key2 = StoreKit.key()
        failing.duringApply = { key2.wipe() }
        failing.failure = RecordingNoteStore.DiskFull()
        let (saver2, session2) = StoreKit.autosaver(try StoreKit.existing("<p>a</p>"), store: failing, keys: { HeldKeys(keys: key2, userId: StoreKit.userId) }, scheduler: scheduler)
        StoreKit.typeAtEnd("b", session2, saver2)
        saver2.flush(.lock)
        #expect(failing.writes.isEmpty)
        #expect(saver2.holdsUnsavedWords)
        #expect(saver2.state == .failed(.writeFailed))
    }
}
