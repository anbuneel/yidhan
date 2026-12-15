import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// What the sign-out confirmation counts: notes this phone holds that the server does
// not, read from the user's own files with no key. Through the real host and store. The
// cases where it must count nothing, or must not read, come first.

@MainActor
extension HostHarness {
    /// A new note saved here while offline: one queued create.
    @discardableResult
    func unsentNote(_ words: String = "Fake unsent words") throws -> LowercaseUUID {
        let (saver, editor, _) = try self.editor(nil)
        Kit.typeAtEnd(words, editor)
        #expect(saver.flush(.debounce))
        return saver.note.noteId
    }

    func userFolder(_ user: LowercaseUUID) -> URL {
        directory.appendingPathComponent(user.value, isDirectory: true)
    }
}

@MainActor
@Suite("Unsent work: where it must count nothing", .serialized)
struct UnsentWorkShouldNotFireTests {
    @Test func everythingSyncedCountsNothing() async throws {
        let harness = try await HostHarness(testAccount: .none)
        try harness.serverNote()
        await harness.unlockAndSettle()
        #expect(harness.host.unsentWork(for: Kit.testUser) == .nothing)
        harness.lock()
        #expect(harness.host.unsentWork(for: Kit.testUser) == .nothing)
    }

    /// A note open on screen with no unsaved words is nothing unsent.
    @Test func aNoteOpenWithNoUnsavedWordsCountsNothing() async throws {
        let harness = try await HostHarness(testAccount: .none)
        let id = LowercaseUUID(try harness.serverNote())!
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        _ = try harness.open(id, in: registry)
        registry.flushAll(.background)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .nothing)
        #expect(harness.draftFiles().isEmpty)
    }

    /// An account that never opened a store here (the switch read as off, not the test
    /// account) holds nothing, and counting makes no file.
    @Test func aReadOnlyAccountCountsNothingAndMakesNoFile() async throws {
        let harness = try await HostHarness(testAccount: TestAccountSetting(userId: Kit.otherUser).withSwitchOff)
        #expect(!harness.unlock())
        #expect(harness.host.unsentWork(for: Kit.testUser) == .nothing)
        #expect(harness.files().isEmpty)
    }

    /// Another account's leftover files never count for the signed-in one, and are never
    /// opened: a file of theirs that cannot be read changes nothing here.
    @Test func anotherAccountsFilesNeverCountAndAreNeverOpened() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        await harness.goOffline()
        try harness.unsentNote()
        harness.lock()
        // The other account: a folder with a file that is not a database.
        let other = harness.userFolder(Kit.otherUser)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: other.appendingPathComponent("notes.sqlite"))

        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))
        // Had the count opened it, the answer would be unknown.
        #expect(harness.host.unsentWork(for: Kit.otherUser) == .unknown)
        // A third account with no folder holds nothing.
        #expect(harness.host.unsentWork(for: LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000005f1")!) == .nothing)
    }

    /// Counting writes nothing: no migration, no row, no file of its own.
    @Test func countingChangesNoFile() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        await harness.goOffline()
        try harness.unsentNote()
        harness.lock()
        let before = harness.files().sorted()
        let url = harness.userFolder(Kit.testUser).appendingPathComponent("notes.sqlite")
        let bytes = try Data(contentsOf: url)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))
        #expect(harness.files().sorted() == before)
        #expect(try Data(contentsOf: url) == bytes)
    }
}

@MainActor
@Suite("Unsent work: what it counts", .serialized)
struct UnsentWorkTests {
    /// An offline edit counts while the sync is open, and after a lock, with no key held.
    @Test func anUnsentEditCountsOpenAndLockedWithNoKey() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        await harness.goOffline()
        try harness.unsentNote()
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))
        harness.lock()
        #expect(harness.holder.isEmpty)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))
    }

    /// One note with several queued writes and links counts once.
    @Test func aNoteCountsOnceNotPerQueueRow() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        await harness.goOffline()
        let id = try harness.unsentNote()
        let tag = try harness.store.createTag(name: "Fake tag", at: Kit.now)
        _ = try harness.store.addTag(tagId: LowercaseUUID(tag.id)!, toNote: id, at: Kit.now)
        _ = try harness.store.setPinned(noteId: id, pinned: true, at: Kit.now)
        #expect(try harness.store.queueEntries().count >= 3)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))
    }

    @Test func blockedAndConflictNotesCount() async throws {
        let harness = try await HostHarness(testAccount: .none)
        let synced = try harness.serverNote()
        await harness.unlockAndSettle()
        await harness.goOffline()
        try harness.unsentNote()
        try await harness.store.queue.write { db in
            try db.execute(sql: "UPDATE syncQueue SET status = 'blocked', blockedAt = 1")
            try db.execute(sql: "UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", arguments: [synced])
        }
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(2))
    }

    @Test func aKeptDraftCounts() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        let drafts = KeptDrafts(for: harness.store)
        let draft = KeptDraft(noteId: LowercaseUUID(UUID()), title: DraftKit.canaryTitle, html: "<p>\(DraftKit.canaryBody)</p>", basedOn: nil, keptAt: 1)
        try drafts.write(draft, keys: HeldKeys(keys: Kit.key(), userId: Kit.testUser))
        harness.lock()
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))
    }

    @Test func queuedTagChangesWithNoNoteAreOtherChanges() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        await harness.goOffline()
        _ = try harness.store.createTag(name: "Fake tag", at: Kit.now)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .otherChanges)
    }

    /// Words still on screen are not in the store, so they do not count by themselves.
    /// Saving the open screens first, as sign-out does, makes them count.
    @Test func wordsStillOnScreenCountOnceTheOpenScreensAreSaved() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        await harness.goOffline()
        let registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd("Fake words on screen", screen.editor)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .nothing)
        registry.flushAll(.background)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))
    }

    // MARK: Unknown, never nothing

    @Test func aFileThatWillNotOpenIsUnknown() async throws {
        let harness = try await HostHarness(testAccount: .none)
        let folder = harness.userFolder(Kit.testUser)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: folder.appendingPathComponent("notes.sqlite"))
        #expect(harness.host.unsentWork(for: Kit.testUser) == .unknown)
    }

    @Test func aDraftsFolderThatCannotBeListedIsUnknown() async throws {
        let harness = try await HostHarness(testAccount: .none)
        await harness.unlockAndSettle()
        harness.lock()
        let drafts = harness.userFolder(Kit.testUser).appendingPathComponent("drafts")
        try? FileManager.default.removeItem(at: drafts)
        try Data("a file where the folder should be".utf8).write(to: drafts)
        #expect(harness.host.unsentWork(for: Kit.testUser) == .unknown)
    }

    @Test func aUserFolderThatIsNotAFolderIsUnknown() async throws {
        let harness = try await HostHarness(testAccount: .none)
        try FileManager.default.createDirectory(at: harness.directory, withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: harness.userFolder(Kit.testUser))
        #expect(harness.host.unsentWork(for: Kit.testUser) == .unknown)
    }

    /// A store with no queue table (a file from some other build) cannot be read.
    @Test func aDatabaseWithoutTheTablesIsUnknown() async throws {
        let harness = try await HostHarness(testAccount: .none)
        let folder = harness.userFolder(Kit.testUser)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: folder.appendingPathComponent("notes.sqlite").path)
        try await queue.write { try $0.execute(sql: "CREATE TABLE other (id TEXT)") }
        try queue.close()
        #expect(harness.host.unsentWork(for: Kit.testUser) == .unknown)
    }
}
