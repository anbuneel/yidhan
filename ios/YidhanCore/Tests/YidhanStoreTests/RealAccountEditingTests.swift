import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The editing switch is on: an account that is not the configured test account now gets
// the local database, the first full pull into it, the queue and uploader, realtime,
// kept drafts, Letters and the note actions. Every test here runs with such an account:
// `Kit.testUser` signs in, and the setting either names no test account (as in CI and the
// committed config) or names another user (as in a build with a test account set).
//
// The cases where nothing may happen come first (CLAUDE.md, "Test where the feature
// should not fire"). The same guards with the switch read as off are in the
// `switchOff…` tests beside each surface.

/// Settings under which `Kit.testUser` is a real account, not the test account.
let realAccountSettings: [TestAccountSetting] = [.none, TestAccountSetting(userId: Kit.otherUser)]

@MainActor
@Suite("Real accounts with the editing switch on: where nothing may happen", .serialized)
struct RealAccountEditingShouldNotFireTests {
    // MARK: First run for an account that already has notes

    /// Until the switch, a real account used the read-only pull and had no local store.
    /// The first unlock now makes one and syncs. That sync, and every trigger after it,
    /// must not queue or send a write for a note this phone did not edit.
    @Test(arguments: realAccountSettings)
    func theFirstSyncOfAnAccountWithNotesQueuesNothingAndSendsNoWrite(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        let ids = try (0..<3).map { try harness.serverNote(title: "Fake title \($0)") }
        let tag = harness.write.serverTag()
        harness.write.serverLink(ids[0], tag)
        await harness.unlockAndSettle()
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(Set(library.map(\.id.value)) == Set(ids))
        #expect(try harness.store.queueEntries().isEmpty)

        // Every other trigger a first session sees: foreground, background, the network
        // coming back, pull to refresh, then a lock and an unlock.
        harness.host.appEnteredBackground()
        harness.host.appBecameActive()
        await harness.session.settle()
        harness.reachability.report(false)
        harness.reachability.report(true)
        await harness.session.settle()
        _ = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        harness.lock()
        #expect(harness.unlock())
        await harness.session.settle()

        #expect(try harness.store.queueEntries().isEmpty)
        #expect(harness.writeRequests.isEmpty, "writes: \(harness.writeRequests.map { "\($0.method) \($0.table)" })")
        #expect(harness.fake.notes.count == 3)
    }

    /// An empty local store is where every real account starts. A first pull that fails
    /// leaves it empty past a sync; that must never read as "the reader deleted
    /// everything". The next sync fills it, and nothing was sent.
    @Test func anEmptyLocalStoreIsNeverReadAsDeletions() async throws {
        let harness = try await HostHarness(testAccount: .none)
        let ids = try (0..<3).map { try harness.serverNote(title: "Fake title \($0)") }
        // Every read fails, as with no network, until `backOnline` counts one.
        let backOnline = Counter()
        for _ in 0..<50 {
            harness.fake.script(.failure(URLError(.notConnectedToInternet))) { backOnline.value == 0 && $0.method == "GET" && $0.table != "schema_version" }
        }
        #expect(harness.unlock())
        await harness.session.settle()
        #expect(try harness.store.counts() == (notes: 0, queue: 0))
        #expect(harness.writeRequests.isEmpty)
        backOnline.add()

        await harness.session.syncAndWait()
        #expect(Set(try harness.store.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser).map(\.id.value)) == Set(ids))
        #expect(try harness.store.queueEntries().isEmpty)
        #expect(harness.writeRequests.isEmpty)
        #expect(harness.fake.notes.count == 3)
    }

    /// Starter notes are for an account set up on this device. An account that already
    /// has notes gets none, even asked directly. (Setup's own step runs only after a
    /// setup here: `SetupExtrasTests.aSecondLaunchOrDeviceSeedsNone`.)
    @Test(arguments: realAccountSettings)
    func anAccountThatAlreadyHasNotesGetsNoStarterNotes(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        try harness.serverNote()
        await harness.unlockAndSettle()
        harness.fake.clearLog()
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        #expect(try harness.store.queueEntries().isEmpty)
        await harness.session.settle()
        #expect(harness.writeRequests.isEmpty)
        #expect(harness.fake.notes.count == 1)
    }

    // MARK: A note that will not decrypt

    @Test(arguments: realAccountSettings)
    func aLockedNoteNeverOpensInTheEditorAndIsNeverSavedOver(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        let id = SyncKit.id()
        // Saved under another key: this device cannot open it.
        let sealed = try harness.write.encrypted(id, title: "Fake", html: "<p>Fake</p>", key: Kit.key(99))
        let stamp = harness.fake.nextStamp()
        harness.fake.put(FakeWriteServer.NoteRow(
            userId: Kit.testUser.value, id: id, createdAt: stamp, displayUpdatedAt: stamp, updatedAt: stamp,
            encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash
        ))
        await harness.unlockAndSettle()
        let opened = try #require(harness.session.openNote(LowercaseUUID(id)!, keys: Kit.key()))
        guard case .locked = opened.opening else {
            Issue.record("a note that will not open must be locked")
            return
        }
        let note = try #require(try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get().first)
        #expect(note.decryptionFailed && note.title.isEmpty && note.content.isEmpty)
        #expect(!NoteActions.offersActions(for: note))
        _ = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        #expect(try harness.store.queueEntries().isEmpty)
        #expect(harness.writeRequests.isEmpty)
        #expect(harness.fake.note(id)?.encryptedPayload == sealed.ciphertext)
        #expect(try harness.store.note(id: LowercaseUUID(id)!)?.encryptedPayload == sealed.ciphertext)
    }

    // MARK: The schema gate

    @Test(arguments: realAccountSettings)
    func aDatabaseBehindTheRequiredVersionStopsEveryWrite(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.fake.schemaVersion = 0
        _ = try harness.serverNote()
        await harness.unlockAndSettle()
        #expect(harness.session.databaseBehind?.applied == 0)
        #expect(!harness.session.mayEdit)
        #expect(harness.session.newNote() == nil)
        #expect(throws: LocalNoteDatabase.Failure.self) { try SyncKit.createNote(in: harness.store) }
        harness.session.requestPush()
        await harness.session.settle()
        #expect(harness.writeRequests.isEmpty)
        #expect(!harness.fake.restRequests.contains { $0.table == "notes" })
    }

    // MARK: One account's data never reaches another

    /// The owner's case 4: sign out of one real account and into another. The second
    /// opens its own store, which holds nothing of the first, and the first's store is
    /// never opened or shown for it.
    @Test func afterSignOutAndSignInAnotherAccountSeesNothingOfTheFirst() async throws {
        let harness = try await HostHarness(testAccount: .none)
        let first = try harness.serverNote(title: "Fake first account title")
        await harness.unlockAndSettle()
        let firstURL = harness.store.databaseURL
        #expect(try harness.store.counts().notes == 1)
        harness.signOut()
        #expect(harness.files().isEmpty)

        try await harness.write.signIn(other: true)
        #expect(harness.unlock(Kit.otherUser, key: Kit.key(3)))
        await harness.session.settle()
        #expect(harness.store.userId == Kit.otherUser)
        #expect(harness.store.databaseURL != firstURL)
        #expect(try harness.store.counts() == (notes: 0, queue: 0))
        #expect(try harness.store.note(id: LowercaseUUID(first)!) == nil)
        if case .success(let notes) = await harness.host.localLibrary(keys: Kit.key(3), userId: Kit.otherUser, refresh: false) {
            #expect(notes.isEmpty)
        }
        // The first account's library is not served from the open session.
        #expect(!harness.host.isOpen(for: Kit.testUser))
        #expect(await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false) == .failure(.server))
        #expect(harness.writeRequests.isEmpty)
    }

    /// Even with the first account's file left on disk (a lock, not a sign-out), the
    /// second account opens its own file and never the first's.
    @Test func aFileLeftOnDiskIsNeverOpenedForAnotherAccount() async throws {
        let harness = try await HostHarness(testAccount: .none)
        try harness.serverNote(title: "Fake first account title")
        await harness.unlockAndSettle()
        let firstURL = harness.store.databaseURL
        harness.lock()
        #expect(FileManager.default.fileExists(atPath: firstURL.path))

        try await harness.write.signIn(other: true)
        #expect(harness.unlock(Kit.otherUser, key: Kit.key(3)))
        await harness.session.settle()
        #expect(harness.store.databaseURL != firstURL)
        #expect(try harness.store.counts() == (notes: 0, queue: 0))
        harness.lock()

        // The first account's file is as it was.
        let reopened = try Kit.open(harness.directory, user: Kit.testUser, setting: .none)
        defer { try? reopened.close() }
        #expect(try reopened.counts() == (notes: 1, queue: 0))
    }

    // MARK: Plaintext from the server

    @Test(arguments: realAccountSettings)
    func aPlaintextRowFailsTheFirstLibraryClosedAndStoresNothing(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        try harness.serverNote(title: "Fake fine")
        harness.write.serverNote(title: "Plaintext", content: "<p>Fake plaintext</p>")
        #expect(harness.unlock())
        let library = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false)
        #expect(library == .failure(.unsafeData))
        #expect(try harness.store.counts() == (notes: 0, queue: 0))
        #expect(harness.writeRequests.isEmpty)
    }

    @Test(arguments: realAccountSettings)
    func aPlaintextRowAfterTheFirstSyncFailsTheLibraryClosed(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        try harness.serverNote(title: "Fake fine")
        await harness.unlockAndSettle()
        harness.write.serverNote(title: "Plaintext", content: "<p>Fake plaintext</p>")
        #expect(await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true) == .failure(.unsafeData))
        #expect(await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false) == .failure(.unsafeData))
        #expect(harness.writeRequests.isEmpty)
    }
}

@MainActor
@Suite("Real accounts with the editing switch on", .serialized)
struct RealAccountEditingTests {
    @Test(arguments: realAccountSettings)
    func anUnlockOpensAStoreRunsTheFirstPullAndStartsRealtime(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        let id = try harness.serverNote(title: "Fake server title")
        #expect(harness.unlock())
        #expect(harness.host.opens == 1)
        #expect(harness.partsBuilt.value == 1)
        #expect(!harness.files().isEmpty)
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(library.map(\.id.value) == [id])
        #expect(library.first?.syncState == .synced)
        await harness.session.engine.realtimeSettled()
        #expect(harness.source.subscribeCount == 1)
        #expect(harness.reachability.isWatching)
        #expect(harness.host.writesNotes(for: Kit.testUser))
    }

    @Test(arguments: realAccountSettings)
    func aSaveIsQueuedAndTheUploaderSendsIt(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        await harness.unlockAndSettle()
        let (saver, editor, store) = try harness.editor(nil)
        Kit.typeAtEnd("Fake new words", editor)
        saver.title = "Fake new title"
        #expect(saver.flush(.debounce))
        await harness.session.settle()
        let noteId = saver.note.noteId
        #expect(harness.fake.note(noteId.value) != nil)
        #expect(try harness.store.isServerConfirmed(noteId: noteId, contentHash: store.basedOn))
        #expect(try harness.store.queueEntries().isEmpty)
        #expect(harness.fake.violations.isEmpty)
    }

    @Test(arguments: realAccountSettings)
    func theNoteActionsLettersAndKeptDraftsAreThere(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        let id = try harness.serverNote()
        await harness.unlockAndSettle()
        #expect(harness.session.letterServer != nil)
        let note = try harness.libraryNote(id)
        #expect(NoteActions.offersActions(for: note))
        let drafts = KeptDrafts(for: harness.store)
        let draft = KeptDraft(noteId: LowercaseUUID(UUID()), title: DraftKit.canaryTitle, html: "<p>\(DraftKit.canaryBody)</p>", basedOn: nil, keptAt: 1)
        try drafts.write(draft, keys: HeldKeys(keys: Kit.key(), userId: Kit.testUser))
        #expect(!harness.draftFiles().isEmpty)
    }

    /// The store's own guards, which said no to a real account before the switch.
    @Test(arguments: realAccountSettings)
    func theStoreTransportPullAndRealtimeAcceptARealAccount(setting: TestAccountSetting) async throws {
        let h = try await WriteHarness.make()
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalNoteDatabase.open(userId: Kit.testUser, testAccount: setting, directory: directory)
        defer { try? store.close() }
        try store.setHydration(.complete, at: Date())
        #expect(try store.hydrationStatus() != nil)
        let server = try h.server(user: Kit.testUser, testAccount: setting)
        _ = try ServerSyncTransport(store: store, server: server, testAccount: setting)
        _ = try SyncPuller(store: store, server: server, testAccount: setting)
        let id = h.serverNote()
        try store.applyRealtimeNote(try h.serverRow(id))
        #expect(try store.counts() == (notes: 1, queue: 0))
    }
}
