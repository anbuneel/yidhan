import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Issue 353: words typed just before a lock are kept, sealed, and offered after the
// next unlock. Every id, title and word here is made up.

@MainActor
@Suite("Kept drafts", .serialized)
struct KeptDraftTests {
    @Test(arguments: [SaveFailure.sqliteError, .databaseBehind])
    func aFailedLockSaveIsKeptThenRestoredAndSavedAfterTheUnlock(failure: SaveFailure) async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" fake last words", screen.editor)
        try harness.makeSaveFail(failure, screen)
        harness.lock()
        #expect(harness.draftFiles() == ["\(id.value).draft"])
        try harness.clearSaveFailure(failure)

        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        let offer = try #require(registry.keptDrafts.offer(for: id))
        #expect(offer.draft?.html == "<p>Fake start fake last words</p>")
        #expect(offer.draft?.title == "Fake title")
        screen = try harness.open(id, in: registry)
        #expect(registry.keptDrafts.standing(id) == .restorable)
        #expect(harness.restore(id, in: registry) == nil)
        #expect(try harness.stored(id)?.content == "<p>Fake start fake last words</p>")
        #expect(try harness.store.note(id: id)?.syncStatus != "conflict")
        #expect(harness.draftFiles().isEmpty, "the draft stayed after its words were saved")
        #expect(registry.keptDrafts.offers.isEmpty)
        #expect(screen.saver.state == .savedLocally)
    }

    @Test func aNeverSavedNoteWithATitleOverTheLimitIsKeptAndRestoredUnderItsOwnId() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(nil, in: registry)
        let id = screen.saver.note.noteId
        Kit.typeAtEnd("Fake body of a new note", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        harness.lock()

        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        #expect(registry.keptDrafts.standing(id) == .newNote)
        #expect(harness.session.openNote(id, keys: Kit.key()) == nil, "the note has no row")
        screen = try harness.openKeptNew(id, in: registry)
        #expect(harness.restore(id, in: registry) == nil)
        // The title is still over the limit: the save fails, and the draft stays.
        #expect(screen.saver.state == .failed(.titleTooLong))
        #expect(harness.draftFiles().count == 1)
        #expect(screen.saver.unsavedWords?.html == "<p>Fake body of a new note</p>")
        #expect(registry.keptDrafts.offer(for: id) == nil, "offered again while its words are on screen")

        screen.saver.title = "Fake short title"
        #expect(screen.saver.flush(.debounce))
        #expect(try harness.stored(id)?.title == "Fake short title")
        #expect(try harness.stored(id)?.content == "<p>Fake body of a new note</p>")
        #expect(harness.draftFiles().isEmpty)
    }

    @Test func aFailedBackgroundSaveKeepsADraftThatALaterSaveRemoves() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd("Fake words before the background", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        registry.flushAll(.background)
        #expect(harness.draftFiles().count == 1)
        // The words are still on screen, so nothing is offered.
        #expect(screen.saver.holdsUnsavedWords)
        #expect(registry.keptDrafts.offers.isEmpty)

        screen.saver.title = "Fake title"
        #expect(screen.saver.flush(.debounce))
        #expect(harness.draftFiles().isEmpty, "a later save left the draft")
    }

    @Test func aFailedBackgroundSaveThenAKillIsOfferedAtTheNextUnlock() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        let id = screen.saver.note.noteId
        Kit.typeAtEnd("Fake words before the kill", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        registry.flushAll(.background)
        // Killed in the background: no lock flush runs.
        registry.retire()
        harness.lock()
        let entries = harness.readDrafts()
        #expect(entries.count == 1)

        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        #expect(registry.keptDrafts.offer(for: id)?.draft?.html == "<p>Fake words before the kill</p>")
    }

    @Test func aBackgroundThenALockLeaveOneDraftWithTheNewestWords() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd("Fake first", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        registry.flushAll(.background)
        Kit.typeAtEnd(" and second", screen.editor)
        harness.lock()
        let entries = harness.readDrafts()
        #expect(entries.count == 1)
        guard case .readable(let draft, _)? = entries.first else {
            Issue.record("no readable draft: \(entries)")
            return
        }
        #expect(draft.html == "<p>Fake first and second</p>")
    }

    @Test func twoLocksInARowLeaveOneDraftWithTheNewestWords() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" one", screen.editor)
        try harness.makeSaveFail(.sqliteError, screen)
        harness.lock()
        let firstBase = harness.readDrafts().first

        // The database still refuses. Restore, type more, lock again.
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        #expect(harness.restore(id, in: registry) == nil)
        #expect(screen.saver.state == .failed(.writeFailed))
        Kit.typeAtEnd(" two", screen.editor)
        harness.lock()
        let entries = harness.readDrafts()
        #expect(entries.count == 1)
        guard case .readable(let draft, _)? = entries.first, case .readable(let first, _)? = firstBase else {
            Issue.record("no readable draft")
            return
        }
        #expect(draft.html == "<p>Fake start one two</p>")
        #expect(draft.basedOn == first.basedOn, "the second draft lost the version the words were based on")
        #expect(draft.keptAt >= first.keptAt)
    }

    /// Codex review on #357: a draft the reader never restored was replaced by different
    /// words when a later save of the same note failed too.
    @Test func aSecondFailedLockNeverReplacesADraftTheReaderHasNotRestored() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" first", screen.editor)
        try harness.makeSaveFail(.sqliteError, screen)
        harness.lock()

        // Not restored: the reader types other words, and that save fails too.
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" second", screen.editor)
        harness.lock()

        let bodies = Set(harness.readDrafts().compactMap { $0.draft?.html })
        #expect(bodies == ["<p>Fake start first</p>", "<p>Fake start second</p>"])

        // Restoring and saving one removes that one file only.
        try harness.clearSaveFailure(.sqliteError)
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        #expect(registry.keptDrafts.offers.count == 2)
        #expect(harness.restore(id, in: registry) == nil)
        #expect(try harness.stored(id)?.content == "<p>Fake start second</p>")
        #expect(harness.readDrafts().compactMap { $0.draft?.html } == ["<p>Fake start first</p>"])
        #expect(registry.keptDrafts.offers.map { $0.draft?.html } == ["<p>Fake start first</p>"])
    }

    @Test func whereTheNoteStandsDecidesWhetherRestoreIsOffered() async throws {
        let harness = try await HostHarness()
        let trashed = LowercaseUUID(try harness.serverNote(title: "Fake one", html: "<p>Fake one</p>"))!
        let conflicted = LowercaseUUID(try harness.serverNote(title: "Fake two", html: "<p>Fake two</p>"))!
        await harness.unlockAndSettle()
        let drafts = KeptDrafts(for: harness.store)
        let held = HeldKeys(keys: Kit.key(), userId: Kit.testUser)
        let gone = LowercaseUUID(UUID())
        for id in [trashed, conflicted, gone] {
            let base = try harness.store.note(id: id)?.contentHash ?? "fake-base"
            try drafts.write(KeptDraft(noteId: id, title: "Fake", html: "<p>Fake kept</p>", basedOn: base, keptAt: 1), keys: held)
        }
        try await harness.store.queue.write { db in
            try db.execute(sql: "UPDATE notes SET deletedAt = 1 WHERE id = ?", arguments: [trashed.value])
            try db.execute(sql: "UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", arguments: [conflicted.value])
        }
        let registry = harness.draftRegistry()
        #expect(registry.keptDrafts.offers.count == 3)
        #expect(registry.keptDrafts.standing(trashed) == .inTrash)
        #expect(registry.keptDrafts.standing(conflicted) == .inConflict)
        #expect(registry.keptDrafts.standing(gone) == .gone)
        for id in [trashed, conflicted, gone] {
            #expect(registry.keptDrafts.copyText(id) == "Fake\n\nFake kept")
        }
        harness.host.schemaGate.update(.databaseBehind(appliedVersion: 0, requiredVersion: 1))
        let fresh = LowercaseUUID(UUID())
        try drafts.write(KeptDraft(noteId: fresh, title: "Fake", html: "<p>Fake</p>", basedOn: nil, keptAt: 1), keys: held)
        registry.keptDrafts.reload()
        #expect(registry.keptDrafts.standing(fresh) == .editingOff)
    }

    @Test func theDraftsGoWhenTheKeyClears() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        try KeptDrafts(for: harness.store).write(
            KeptDraft(noteId: LowercaseUUID(UUID()), title: "Fake", html: "<p>Fake</p>", basedOn: nil, keptAt: 1),
            keys: HeldKeys(keys: Kit.key(), userId: Kit.testUser)
        )
        registry.keptDrafts.reload()
        #expect(registry.keptDrafts.offers.count == 1)
        harness.lock()
        #expect(registry.keptDrafts.offers.isEmpty, "decrypted drafts outlived the key")
        #expect(registry.keptDrafts.isRetired)
        #expect(harness.draftFiles().count == 1)
    }

    // MARK: The cipher

    @Test func aDraftNeverOpensAsANoteRowAndANoteRowNeverOpensAsADraft() throws {
        let noteId = LowercaseUUID(UUID())
        let draft = KeptDraft(noteId: noteId, title: "Fake", html: "<p>Fake</p>", basedOn: nil, keptAt: 1)
        let sealed = try KeptDraftCipher.seal(draft, userId: Kit.testUser, keys: Kit.key())
        #expect(try KeptDraftCipher.open(sealed, noteId: noteId, userId: Kit.testUser, keys: Kit.key()) == draft)
        #expect(throws: NoteCipher.Failure.didNotDecrypt) {
            try NoteCipher.decrypt(ciphertext: sealed.ciphertext, iv: sealed.iv, noteId: noteId, userId: Kit.testUser, keys: Kit.key())
        }
        let note = try NoteCipher.encrypt(ValidatedNote(title: "Fake", content: "<p>Fake</p>"), noteId: noteId, userId: Kit.testUser, keys: Kit.key())
        #expect(throws: KeptDraftCipher.Failure.cannotOpen) {
            try KeptDraftCipher.open(SealedKeptDraft(iv: note.iv, ciphertext: note.ciphertext), noteId: noteId, userId: Kit.testUser, keys: Kit.key())
        }
        // Another note, another user, another key.
        #expect(throws: KeptDraftCipher.Failure.cannotOpen) { try KeptDraftCipher.open(sealed, noteId: LowercaseUUID(UUID()), userId: Kit.testUser, keys: Kit.key()) }
        #expect(throws: KeptDraftCipher.Failure.cannotOpen) { try KeptDraftCipher.open(sealed, noteId: noteId, userId: Kit.otherUser, keys: Kit.key()) }
        #expect(throws: KeptDraftCipher.Failure.cannotOpen) { try KeptDraftCipher.open(sealed, noteId: noteId, userId: Kit.testUser, keys: Kit.key(9)) }
        // A wiped key seals nothing.
        let wiped = Kit.key()
        wiped.wipe()
        #expect(throws: KeptDraftCipher.Failure.cannotSeal) { try KeptDraftCipher.seal(draft, userId: Kit.testUser, keys: wiped) }
    }
}
