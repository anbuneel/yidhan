import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Issue 353: where a kept draft must not appear, must not be applied, and must not
// leak. Written before the cases where it should.

@MainActor
@Suite("Kept drafts: where they should not fire", .serialized)
struct KeptDraftShouldNotFireTests {
    // MARK: A save that succeeds keeps nothing

    @Test(arguments: ["lock", "auto-lock", "sign-out", "background", "close"])
    func aSaveThatSucceedsWritesNoDraft(path: String) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd("Fake words that save", screen.editor)
        switch path {
        case "lock", "auto-lock":
            // Auto-lock and Lock both end in `VaultKeyHolder.clear()`.
            harness.lock()
        case "sign-out":
            harness.signOut()
        case "background":
            registry.flushAll(.background)
        default:
            #expect(registry.closeBeforeLocalChange(screen.saver.note.noteId))
        }
        #expect(harness.draftFiles().isEmpty, "a draft was kept for words that saved: \(harness.draftFiles())")
        #expect(!harness.files().contains { $0.hasSuffix(".draft") || $0.hasSuffix("kept-drafts-lost") })
    }

    @Test func aFlushWithNothingUnsavedKeepsNothing() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote())!
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        _ = try harness.open(id, in: registry)
        registry.flushAll(.background)
        harness.lock()
        #expect(harness.draftFiles().isEmpty)
    }

    // MARK: Another account

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test func switchOffANonTestAccountNeverGetsADraftFile() async throws {
        let harness = try await HostHarness(testAccount: TestAccountSetting(userId: Kit.otherUser).withSwitchOff)
        #expect(!harness.unlock(), "the switch let another account open")
        harness.holder.clear()
        #expect(harness.files().isEmpty)

        // The draft store refuses on its own too.
        let drafts = KeptDrafts(
            userDirectory: harness.directory.appendingPathComponent(Kit.testUser.value),
            userId: Kit.testUser,
            mayWrite: EditingPermission.allowsEditing(userId: Kit.testUser, testAccount: TestAccountSetting(userId: Kit.otherUser).withSwitchOff)
        )
        let draft = KeptDraft(noteId: LowercaseUUID(UUID()), title: DraftKit.canaryTitle, html: "<p>\(DraftKit.canaryBody)</p>", basedOn: nil, keptAt: 1)
        #expect(throws: KeptDrafts.Failure.notAllowed) { try drafts.write(draft, keys: HeldKeys(keys: Kit.key(), userId: Kit.testUser)) }
        drafts.recordLoss()
        #expect(harness.files().isEmpty, "files: \(harness.files())")
        #expect(!drafts.wordsWereLost, "a loss was recorded for an account that keeps no drafts")
    }

    // MARK: Slot names

    /// A slot is `<noteId>` or `<noteId>.<n>`, n of 2 or more. Any other name, given to a
    /// write or a delete or found in the folder, is refused or skipped, and nothing
    /// outside the folder is touched.
    @Test func aSlotThatIsMalformedOrLeavesTheFolderIsRefusedAndSkipped() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kept-slots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let userDir = root.appendingPathComponent(Kit.testUser.value, isDirectory: true)
        let drafts = KeptDrafts(userDirectory: userDir, userId: Kit.testUser, mayWrite: true)
        let keys = HeldKeys(keys: Kit.key(), userId: Kit.testUser)
        let id = LowercaseUUID(UUID())
        let other = LowercaseUUID(UUID())
        let draft = KeptDraft(noteId: id, title: "Fake title", html: "<p>Fake words</p>", basedOn: nil, keptAt: 1)
        let first = try drafts.write(draft, keys: keys)
        #expect(first == id.value)
        let folder = userDir.appendingPathComponent("drafts", isDirectory: true)
        let sealed = try Data(contentsOf: folder.appendingPathComponent("\(first).draft"))

        // A file beside the folder that a bad slot might reach.
        let outside = userDir.appendingPathComponent("outside.draft")
        try Data("fake".utf8).write(to: outside)

        let bad = [
            "../outside", "..", ".", "", "/tmp/fake", "\(id.value)/../../outside",
            id.value.uppercased(), "\(id.value).1", "\(id.value).0", "\(id.value).02", "\(id.value).-3",
            "\(id.value).2.3", "\(id.value).x", "\(id.value).", "\(id.value).draft", other.value, "fake",
        ]
        for slot in bad {
            #expect(throws: KeptDrafts.Failure.cannotWrite, "slot \(slot)") { try drafts.write(draft, keys: keys, replacing: slot) }
            drafts.delete(slot: slot)
        }
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["\(id.value).draft"])

        // Files with those names in the folder are never read. An upper-case name of
        // another note can exist on any disk. The same note's upper-case name is a
        // separate file only on a case-sensitive disk, as on an iPhone; on a
        // case-insensitive one (the simulator, a Mac) it is the lower-case file itself.
        var names = ["\(other.value.uppercased()).draft", "\(id.value).1.draft", "\(id.value).02.draft", "\(id.value).2.3.draft",
                     "\(id.value).x.draft", "fake.draft", "\(id.value).2.draft.tmp"]
        if try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames == true {
            names.append("\(id.value.uppercased()).draft")
        }
        for name in names {
            try sealed.write(to: folder.appendingPathComponent(name))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains("\(other.value.uppercased()).draft"))
        try sealed.write(to: folder.appendingPathComponent("\(id.value).2.draft"))
        let slots = drafts.entries(keys: Kit.key()).map(\.slot).sorted()
        #expect(slots == [id.value, "\(id.value).2"])

        // A valid slot of this note is replaced in place; a free slot comes next.
        #expect(try drafts.write(draft, keys: keys, replacing: "\(id.value).2") == "\(id.value).2")
        #expect(try drafts.write(draft, keys: keys) == "\(id.value).3")
    }

    // MARK: No plain text on disk

    @Test(arguments: SaveFailure.allCases)
    func noPlainTextReachesTheDiskTheFileNameOrAnError(failure: SaveFailure) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd(DraftKit.canaryBody, screen.editor)
        screen.saver.title = DraftKit.canaryTitle
        try harness.makeSaveFail(failure, screen)
        harness.lock()
        #expect(harness.draftFiles().count == 1)

        for (url, data) in Kit.allFiles(under: harness.directory) {
            for phrase in [DraftKit.canaryTitle, DraftKit.canaryBody, "canary"] {
                #expect(!Kit.contains(data, phrase), "\(phrase) in \(url.lastPathComponent)")
                #expect(!url.path.contains(phrase))
            }
        }
        // The draft store's errors carry no words.
        for error in [KeptDrafts.Failure.notAllowed, .wrongUser, .cannotSeal, .cannotWrite] {
            #expect(!String(describing: error).contains("canary"))
        }
    }

    // MARK: Users

    @Test func userADraftIsNeverOfferedToReadByOrDeletedByUserB() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        let noteId = screen.saver.note.noteId
        Kit.typeAtEnd(DraftKit.canaryBody, screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        harness.lock()
        let aFile = harness.draftFolder.appendingPathComponent("\(noteId.value).draft")
        #expect(FileManager.default.fileExists(atPath: aFile.path))

        // B's drafts, beside A's, with B's key and B's own key copy of the bytes.
        let bDirectory = harness.directory.appendingPathComponent(Kit.otherUser.value)
        let b = KeptDrafts(userDirectory: bDirectory, userId: Kit.otherUser, mayWrite: true)
        #expect(b.entries(keys: Kit.key(9)).isEmpty, "B was offered A's draft")
        #expect(b.entries(keys: Kit.key()).isEmpty)
        b.delete(slot: noteId.value)
        #expect(FileManager.default.fileExists(atPath: aFile.path), "B deleted A's draft")

        // A's sealed file copied into B's folder does not open for B, even with A's key.
        try FileManager.default.createDirectory(at: b.folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: aFile, to: b.folder.appendingPathComponent(aFile.lastPathComponent))
        #expect(b.entries(keys: Kit.key()) == [.unreadable(noteId: noteId, slot: noteId.value)])
        // A key holder for B never writes into A's folder.
        let aDrafts = KeptDrafts(userDirectory: harness.draftFolder.deletingLastPathComponent(), userId: Kit.testUser, mayWrite: true)
        let draft = KeptDraft(noteId: noteId, title: "Fake", html: "<p>Fake</p>", basedOn: nil, keptAt: 2)
        #expect(throws: KeptDrafts.Failure.wrongUser) { try aDrafts.write(draft, keys: HeldKeys(keys: Kit.key(9), userId: Kit.otherUser)) }
        #expect(harness.readDrafts().count == 1)
    }

    @Test func signOutRemovesTheDraftsAndARefusedSessionKeepsThem() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd(DraftKit.canaryBody, screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        // A refused session: AppSession locks and closes, and deletes nothing.
        harness.lock()
        #expect(harness.draftFiles().count == 1, "a refused session lost the draft")
        // A launch with nobody signed in deletes nothing either: the next unlock finds it.
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        #expect(registry.keptDrafts.offers.count == 1)

        // Another failure that cannot be kept, so a loss is recorded too.
        screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd("Fake more", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        registry.keptDrafts.drafts.beforeWrite = { _ in throw DraftKit.FakeWriteError.refused }
        harness.signOut()
        #expect(harness.draftFiles().isEmpty, "sign-out kept a draft")
        #expect(harness.files().isEmpty, "files: \(harness.files())")
        await harness.unlockAndSettle()
        #expect(harness.draftRegistry().keptDrafts.offers.isEmpty)
        #expect(!harness.draftRegistry().keptDrafts.wordsWereLost, "a loss outlived the sign-out")
    }

    // MARK: Never applied without a tap; never over newer words

    @Test func aDraftIsNeverAppliedWithoutATapAndNeverReplacesWordsTypedAfterTheUnlock() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" fake kept", screen.editor)
        try harness.makeSaveFail(.sqliteError, screen)
        harness.lock()
        try harness.clearSaveFailure(.sqliteError)
        await harness.unlockAndSettle()

        registry = harness.draftRegistry()
        screen = try harness.open(id, in: registry)
        #expect(registry.keptDrafts.offer(for: id) != nil)
        // Opening, syncing, a store change and a background flush apply nothing.
        registry.settleConflicts()
        registry.settleRemoved()
        registry.flushAll(.background)
        harness.session.requestFullSync()
        await harness.session.settle()
        #expect(!screen.saver.holdsUnsavedWords)
        #expect(try harness.stored(id)?.content == "<p>Fake start</p>")

        // Words typed after the unlock: Restore refuses and changes nothing.
        Kit.typeAtEnd(" fake new", screen.editor)
        #expect(harness.restore(id, in: registry) == .unsavedWordsOnScreen)
        #expect(screen.saver.flush(.debounce))
        #expect(try harness.stored(id)?.content == "<p>Fake start fake new</p>")
        // Saved here, not synced yet: Restore would write over them, so it is not offered.
        #expect(registry.keptDrafts.standing(id) == .changedHere)
        #expect(harness.restore(id, in: registry) == .notRestorable(.changedHere))
        #expect(try harness.stored(id)?.content == "<p>Fake start fake new</p>")
        #expect(harness.draftFiles().count == 1, "the draft went without the reader's choice")
        // Copy still works.
        #expect(registry.keptDrafts.copyText(id)?.contains("fake kept") == true)
    }

    @Test func aRestoreOverAnotherDevicesNewerCopyRecordsAConflict() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        let noteId = LowercaseUUID(id)!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        var screen = try harness.open(noteId, in: registry)
        Kit.typeAtEnd(" fake kept", screen.editor)
        try harness.makeSaveFail(.databaseBehind, screen)
        harness.lock()
        try harness.clearSaveFailure(.databaseBehind)
        // Another device saves a newer copy while this one is locked.
        try harness.serverNote(title: "Fake title", html: "<p>Fake newer</p>", id: id)
        await harness.unlockAndSettle()
        #expect(try harness.stored(noteId)?.content == "<p>Fake newer</p>")

        registry = harness.draftRegistry()
        screen = try harness.open(noteId, in: registry)
        #expect(registry.keptDrafts.standing(noteId) == .restorable)
        #expect(harness.restore(noteId, in: registry) == nil)
        let row = try #require(try harness.store.note(id: noteId))
        #expect(row.syncStatus == "conflict", "the newer copy was written over")
        let preview = try #require(try harness.session.conflictPreview(noteId: noteId, keys: Kit.key()))
        #expect(preview.local == .opened(title: "Fake title", content: "<p>Fake start fake kept</p>"))
        #expect(preview.server == .opened(title: "Fake title", content: "<p>Fake newer</p>"))
        #expect(harness.draftFiles().isEmpty, "the draft stayed after its words were saved")
    }

    @Test func aDraftForALockedNoteNeverSavesOverIt() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        // A row this key cannot open, and a draft kept for it.
        let note = Kit.existing("<p>Fake</p>")
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: "Fake", content: "<p>Fake</p>"), noteId: note.noteId, userId: Kit.testUser, keys: Kit.key(9))
        try harness.store.insertSyncedNoteForDebug(noteId: note.noteId, encrypted: sealed, at: Kit.now)
        let before = try #require(try harness.store.note(id: note.noteId))
        let drafts = KeptDrafts(for: harness.store)
        try drafts.write(KeptDraft(noteId: note.noteId, title: "Fake", html: "<p>Fake kept</p>", basedOn: before.contentHash, keptAt: 1), keys: HeldKeys(keys: Kit.key(), userId: Kit.testUser))

        let registry = harness.draftRegistry()
        #expect(registry.keptDrafts.standing(note.noteId) == .locked)
        if case .locked? = harness.session.openNote(note.noteId, keys: Kit.key())?.opening {} else {
            Issue.record("the locked note opened")
        }
        #expect(harness.restore(note.noteId, in: registry) != nil)
        #expect(try harness.store.note(id: note.noteId) == before, "the locked note was saved over")
        #expect(registry.keptDrafts.copyText(note.noteId)?.contains("Fake kept") == true)
        registry.keptDrafts.discard(note.noteId)
        #expect(try harness.store.note(id: note.noteId) == before)
    }

    // MARK: The lock is never blocked

    @Test(arguments: [false, true])
    func aLockWhoseDraftWriteFailsStillLocksAndSaysSo(markerFailsToo: Bool) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        weak var gone: FakeScreen?
        do {
            let screen = try harness.open(nil, in: registry)
            Kit.typeAtEnd(DraftKit.canaryBody, screen.editor)
            try harness.makeSaveFail(.titleTooLong, screen)
            gone = screen
        }
        registry.keptDrafts.drafts.beforeWrite = { _ in throw DraftKit.FakeWriteError.refused }
        if markerFailsToo { registry.keptDrafts.drafts.beforeMarkingLoss = { throw DraftKit.FakeWriteError.refused } }
        harness.lock()
        #expect(harness.holder.isEmpty, "the key is still held")
        #expect(registry.isRetired && registry.count == 0)
        #expect(gone == nil, "a decrypted screen outlived the key")
        #expect(harness.host.session == nil)
        #expect(harness.draftFiles().isEmpty)

        // The next unlock says words were lost; dismissing it clears it.
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        #expect(registry.keptDrafts.wordsWereLost, "the loss was silent")
        registry.keptDrafts.dismissLoss()
        #expect(!harness.draftRegistry().keptDrafts.wordsWereLost)
    }

    // MARK: Files

    @Test func aDiscardDeletesTheOneFileAndNothingElse() async throws {
        let harness = try await HostHarness()
        let kept = LowercaseUUID(try harness.serverNote(title: "Fake one", html: "<p>Fake one</p>"))!
        let other = LowercaseUUID(try harness.serverNote(title: "Fake two", html: "<p>Fake two</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        let a = try harness.open(kept, in: registry), b = try harness.open(other, in: registry)
        Kit.typeAtEnd(" fake a", a.editor)
        Kit.typeAtEnd(" fake b", b.editor)
        try harness.makeSaveFail(.titleTooLong, a)
        try harness.makeSaveFail(.titleTooLong, b)
        harness.lock()
        #expect(harness.draftFiles().count == 2)
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        let rowsBefore = try harness.store.counts()
        let queueBefore = try harness.store.queueEntries()
        registry.keptDrafts.discard(kept)
        #expect(harness.draftFiles() == ["\(other.value).draft"])
        #expect(try harness.store.counts() == rowsBefore)
        #expect(try harness.store.queueEntries() == queueBefore)
        #expect(try harness.stored(kept)?.content == "<p>Fake one</p>")
        #expect(registry.keptDrafts.offers.map(\.noteId) == [other])
    }

    @Test func aCrashBetweenTheDraftWriteAndTheKeyWipeLeavesAReadableDraft() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        let screen = try harness.open(nil, in: registry)
        Kit.typeAtEnd("Fake words before the crash", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        // The lock's flush runs; the process dies before the wipe.
        registry.flushAll(.lock)
        let entries = harness.readDrafts()
        guard case .readable(let draft, _)? = entries.first else {
            Issue.record("no readable draft: \(entries)")
            return
        }
        #expect(draft.html == "<p>Fake words before the crash</p>")
        #expect(draft.title == DraftKit.longTitle)
        #expect(draft.basedOn == nil)
        #expect(!harness.draftFiles().contains { !$0.hasSuffix(".draft") }, "a temporary file was left: \(harness.draftFiles())")
    }

    @Test func aDraftIsNotSyncedExportedSearchedOrShared() async throws {
        let harness = try await HostHarness()
        let id = LowercaseUUID(try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>"))!
        await harness.unlockAndSettle()
        var registry = harness.draftRegistry()
        let screen = try harness.open(id, in: registry)
        Kit.typeAtEnd(" \(DraftKit.canaryBody)", screen.editor)
        try harness.makeSaveFail(.titleTooLong, screen)
        let requestsBefore = harness.fake.requests.count
        harness.lock()
        await harness.unlockAndSettle()
        registry = harness.draftRegistry()
        #expect(registry.keptDrafts.offers.count == 1)
        harness.session.requestFullSync()
        await harness.session.settle()

        // Not synced: nothing queued, and no write request since the lock.
        #expect(try harness.store.queueEntries().isEmpty)
        #expect(!harness.fake.requests.dropFirst(requestsBefore).contains { $0.method != "GET" })
        // The library (which export and search read) holds the stored note only.
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(library.count == 1)
        let preview = library.first?.preview?.preview ?? ""
        #expect(preview == "Fake start", "preview: \(preview)")
        // A letter is made from the stored row only.
        let source = try harness.store.letterSource(noteId: id, keys: Kit.key(), keysUserId: Kit.testUser)
        #expect(!String(describing: source).contains("canary"))
    }

    @Test(arguments: ["corrupt", "empty", "another key", "not json", "wrong format"])
    func aBadDraftFileDoesNotCrashTheUnlockOrBlockTheLibrary(kind: String) async throws {
        let harness = try await HostHarness()
        try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(UUID())
        let drafts = KeptDrafts(for: harness.store)
        try drafts.write(KeptDraft(noteId: noteId, title: "Fake", html: "<p>Fake</p>", basedOn: nil, keptAt: 1), keys: HeldKeys(keys: kind == "another key" ? Kit.key(9) : Kit.key(), userId: Kit.testUser))
        let file = drafts.folder.appendingPathComponent("\(noteId.value).draft")
        switch kind {
        case "corrupt":
            var data = try Data(contentsOf: file)
            data[data.count / 2] ^= 0x01
            try data.write(to: file)
        case "empty": try Data().write(to: file)
        case "not json": try Data("fake".utf8).write(to: file)
        case "wrong format": try Data(#"{"format":2,"iv":"","ciphertext":""}"#.utf8).write(to: file)
        default: break
        }
        harness.lock()
        await harness.unlockAndSettle()
        let registry = harness.draftRegistry()
        if kind == "corrupt" {
            // A flipped byte may land in the base64 text or the JSON; either way it does
            // not open as the original draft.
            #expect(registry.keptDrafts.offers.first?.draft == nil)
        } else {
            #expect(registry.keptDrafts.offers == [.init(slot: noteId.value, noteId: noteId, draft: nil)])
        }
        #expect(registry.keptDrafts.standing(noteId) == .unreadable)
        #expect(registry.keptDrafts.copyText(noteId) == nil)
        let library = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false)
        #expect((try? library.get())?.count == 1, "the library was blocked")
        // Kept until the reader discards it.
        #expect(harness.draftFiles().count == 1)
        registry.keptDrafts.discard(noteId)
        #expect(harness.draftFiles().isEmpty)
    }
}
