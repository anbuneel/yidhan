import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Issue 353, second review of PR 357: a restore never writes over a version it does not
// know, acts on the draft the reader chose, and changes nothing when it cannot finish.
// Every id, title and word here is made up.

@MainActor
@Suite("Kept drafts: restore", .serialized)
struct KeptDraftRestoreTests {
    /// Finding 1: a draft kept before the note's first save has no base. Once the note
    /// has a row, saved here and synced, a restore would write over it unchecked.
    @Test func aDraftWithNoBaseIsNeverRestoredOverARowSavedSince() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(nil, in: registry)
        let id = screen.saver.note.noteId
        Kit.typeAtEnd("Fake kept words", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        harness.lock()

        // Open the never-saved note from Review, type other words, save without Restore.
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.openKeptNew(id, in: registry)
        Kit.typeAtEnd("Fake later words", screen.editor)
        screen.saver.title = "Fake later title"
        #expect(screen.saver.flush(.debounce))
        // Pending here: nothing the draft knows.
        #expect(registry.keptDrafts.standing(id) == .changedHere)
        await harness.session.settle()
        #expect(try harness.store.note(id: id)?.syncStatus == "synced")
        #expect(registry.keptDrafts.standing(id) == .changedHere)
        #expect(harness.restore(id, in: registry) == .notRestorable(.changedHere))
        #expect(try harness.stored(id)?.content == "<p>Fake later words</p>")
        #expect(try harness.stored(id)?.title == "Fake later title")
        #expect(harness.draftFiles().count == 1, "Copy and Discard still need the draft")
        #expect(registry.keptDrafts.copyText(id) != nil)
    }

    /// Finding 2: restored words that the store already holds have nothing to save. The
    /// draft goes, and the screen's base stays the stored version, so the next edit
    /// records no false conflict.
    @Test func aRestoreOfWordsTheStoreAlreadyHoldsDeletesTheDraftAndKeepsTheBase() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" one", screen.editor)
        try harness.makeSaveFail(.sqliteError, screen)
        harness.lock()
        try harness.clearSaveFailure(.sqliteError)

        // The same words typed again and saved, then synced.
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" one", screen.editor)
        #expect(screen.saver.flush(.debounce))
        await harness.session.settle()
        let row = try #require(try harness.store.note(id: id))
        #expect(row.syncStatus == "synced")
        #expect(registry.keptDrafts.standing(id) == .restorable)

        #expect(harness.restore(id, in: registry) == nil)
        #expect(harness.draftFiles().isEmpty, "the needless draft stayed")
        #expect(registry.store(id)?.basedOn == row.contentHash, "the base stayed at the draft's old version")
        registry.remove(id)
        #expect(registry.keptDrafts.offers.isEmpty, "offered again after the screen closed")

        screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" two", screen.editor)
        #expect(screen.saver.flush(.debounce))
        #expect(try harness.store.note(id: id)?.syncStatus != "conflict", "a false conflict")
        #expect(try harness.stored(id)?.content == "<p>Fake start one two</p>")
    }

    /// Finding 3: with two drafts of one note, the one the reader chose in the Review
    /// sheet is the one the note screen offers, restores and deletes. The other is
    /// offered after.
    @Test func theDraftTheReaderChoseIsTheOneOfferedRestoredAndDeleted() async throws {
        let harness = try await HostHarness()
        let (id, registry) = try await twoDrafts(harness)
        let older = try #require(registry.keptDrafts.offers.first { $0.draft?.html == "<p>Fake start first</p>" })
        let newer = try #require(registry.keptDrafts.offers.first { $0.draft?.html == "<p>Fake start second</p>" })
        #expect(registry.keptDrafts.offer(for: id) == newer, "the newest is offered when none was chosen")

        registry.keptDrafts.choose(older)
        #expect(registry.keptDrafts.offer(for: id) == older)
        #expect(registry.keptDrafts.copyText(id)?.contains("Fake start first") == true)
        _ = try harness.open(id, in: registry)
        #expect(harness.restore(id, in: registry) == nil)
        #expect(try harness.stored(id)?.content == "<p>Fake start first</p>")
        #expect(harness.readDrafts().compactMap { $0.draft?.html } == ["<p>Fake start second</p>"])
        #expect(registry.keptDrafts.offer(for: id) == newer, "the other draft is offered after")
    }

    @Test func aRestoreActsOnTheSlotTheReaderSawAndNoOther() async throws {
        let harness = try await HostHarness()
        let (id, registry) = try await twoDrafts(harness)
        let older = try #require(registry.keptDrafts.offers.first { $0.draft?.html == "<p>Fake start first</p>" })
        _ = try harness.open(id, in: registry)
        // A slot of another note, or one that is not offered, is refused.
        #expect(harness.restore(LowercaseUUID(UUID()), slot: older.slot, in: registry) == .notOffered)
        #expect(harness.restore(id, slot: "\(id.value).9", in: registry) == .notOffered)
        #expect(harness.draftFiles().count == 2)

        #expect(harness.restore(id, slot: older.slot, in: registry) == nil)
        #expect(try harness.stored(id)?.content == "<p>Fake start first</p>")
        #expect(harness.readDrafts().compactMap { $0.draft?.html } == ["<p>Fake start second</p>"])
    }

    /// Finding 6: a screen that cannot take the words changes nothing: the base, the
    /// draft and the offer stay as they were.
    @Test func aScreenThatCannotTakeTheWordsChangesNothing() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" kept", screen.editor)
        try harness.makeSaveFail(.sqliteError, screen)
        harness.lock()
        try harness.clearSaveFailure(.sqliteError)

        // Another device's newer copy, so the draft's base differs from the screen's.
        try harness.serverNote(title: "Fake title", html: "<p>Fake newer</p>", id: id.value)
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        let base = registry.store(id)?.basedOn
        let offer = try #require(registry.keptDrafts.offer(for: id))
        #expect(offer.draft?.basedOn != base)

        let refusal = registry.restoreDraft(id) { _, _, _ in false }
        #expect(refusal == .notApplied)
        #expect(registry.store(id)?.basedOn == base, "the base moved")
        #expect(registry.keptDrafts.offer(for: id) == offer, "the draft was hidden")
        #expect(harness.draftFiles().count == 1)
        #expect(!screen.saver.holdsUnsavedWords)
    }

    /// Finding 5: restore, a failed save, "Leave without saving", then a lock. The
    /// restored draft stays, once, with its words; nothing is recorded as lost.
    @Test func aRestoreThenAFailedSaveThenLeavingThenALockKeepsOneDraft() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" kept", screen.editor)
        try harness.makeSaveFail(.sqliteError, screen)
        harness.lock()

        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        #expect(harness.restore(id, in: registry) == nil)
        #expect(screen.saver.state == .failed(.writeFailed))
        // Leave without saving.
        screen.close()
        registry.remove(id)
        #expect(registry.keptDrafts.offer(for: id) != nil, "the kept words are offered again")
        harness.lock()

        let drafts = harness.readDrafts()
        #expect(drafts.count == 1)
        #expect(drafts.first?.draft?.html == "<p>Fake start kept</p>")
        #expect(!registry.keptDrafts.drafts.wordsWereLost)
    }

    // MARK: Kit

    /// Two drafts of one note, as the Codex review's case makes them: a lock keeps the
    /// first, the reader types other words without a restore, and the next lock keeps
    /// those beside it. Returns an unlocked registry with the failure cleared.
    private func twoDrafts(_ harness: HostHarness) async throws -> (LowercaseUUID, OpenNoteRegistry<FakeScreen>) {
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" first", screen.editor)
        try harness.makeSaveFail(.sqliteError, screen)
        harness.lock()
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" second", screen.editor)
        harness.lock()
        try harness.clearSaveFailure(.sqliteError)
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        #expect(registry.keptDrafts.offers.count == 2)
        return (id, registry)
    }
}
