import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-5: the sync wiring, where it should fire.

@MainActor
@Suite("Sync wiring", .serialized)
struct NoteSyncHostTests {
    @Test func anUnlockHydratesThenStartsRealtimeAndTheLibraryWaitsForIt() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake server title", html: "<p>Fake server words</p>")
        #expect(harness.unlock())
        // The first library read waits for the first sync, so it is not empty.
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        let note = try #require(library.first)
        #expect(note.id.value == id)
        #expect(note.title == "Fake server title")
        #expect(note.syncState == .synced)
        await harness.session.engine.realtimeSettled()
        #expect(harness.source.subscribeCount == 1)
        #expect(harness.source.isOpen)
        #expect(try harness.store.needsHydration() == false)
        // The schema check and the separate min_ios_version check each ran once, before the first pull.
        let schemaReads = harness.fake.restRequests
            .filter { $0.table == "schema_version" }
            .compactMap { req in req.query.first { $0.0 == "select" }?.1 }
        #expect(harness.fake.restRequests.first?.table == "schema_version")
        #expect(schemaReads == ["version", "min_ios_version"])
    }

    @Test func aLocalSaveIsPushedAndThenReadsSynced() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let changes = harness.localChanges
        let (saver, editor, store) = try harness.editor(nil)
        Kit.typeAtEnd("Fake new words", editor)
        saver.title = "Fake new title"
        #expect(saver.flush(.debounce))
        #expect(harness.localChanges > changes, "the library reloads after a local save")
        await harness.session.settle()
        let noteId = saver.note.noteId
        #expect(harness.fake.note(noteId.value) != nil)
        #expect(try harness.store.isServerConfirmed(noteId: noteId, contentHash: store.basedOn))
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(library.first?.title == "Fake new title")
        #expect(library.first?.syncState == .synced)
        #expect(harness.fake.violations.isEmpty)
    }

    @Test func aPendingNoteReadsPendingUntilTheServerAnswers() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.fake.script(.failure(URLError(.notConnectedToInternet))) { $0.method == "GET" && $0.table == "notes" }
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake offline words", editor)
        saver.flush(.debounce)
        await harness.session.settle()
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(library.first?.syncState == .pending)
    }

    @Test func aFailedPushIsRetriedOnItsOwnWhenItIsDue() async throws {
        let harness = try await HostHarness(retryPolicy: RetryPolicy(baseMilliseconds: 40, maxMilliseconds: 40))
        await harness.unlockAndSettle()
        harness.fake.script(.failure(URLError(.timedOut))) { $0.method == "GET" && $0.table == "notes" }
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake words", editor)
        saver.flush(.debounce)
        await harness.session.settle()
        let failed = try #require(try harness.store.queueEntries().first)
        #expect(failed.retryCount == 0 && failed.lastAttemptAt != nil, "no answer uses up no try, and the entry still waits")
        await harness.until { harness.session.retryRuns == 1 && !harness.session.isSyncing && harness.store.queueEntriesOrEmpty.isEmpty }
        #expect(harness.session.retryRuns == 1)
        #expect(try harness.store.queueEntries().isEmpty)
    }

    @Test func returningToTheForegroundResubscribesRealtimeAndSyncs() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        // The system ended the socket while the app was away.
        harness.session.engine.stopRealtime()
        await harness.session.engine.realtimeSettled()
        #expect(!harness.source.isOpen)
        harness.host.appEnteredBackground()
        harness.host.appBecameActive()
        await harness.session.settle()
        await harness.session.engine.realtimeSettled()
        #expect(harness.session.fullSyncRuns == runs + 1)
        #expect(harness.source.isOpen)
        #expect(harness.source.subscribeCount == 2)
    }

    @Test func theNetworkComingBackRunsAFullSync() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        harness.reachability.report(true)   // the first report is the starting state
        harness.reachability.report(false)
        harness.reachability.report(true)
        await harness.until { harness.session.fullSyncRuns > runs }
        await harness.session.settle()
        #expect(harness.session.fullSyncRuns == runs + 1)
    }

    @Test func anotherDevicesEditArrivesByRealtimeAndTheLibraryReloads() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake first", html: "<p>Fake first</p>")
        await harness.unlockAndSettle()
        let changes = harness.localChanges
        try harness.write.otherDeviceWrites(id, title: "Fake second", html: "<p>Fake second</p>")
        harness.source.send(try harness.write.upsertEvent(id))
        await harness.until { harness.localChanges > changes }
        #expect(harness.localChanges > changes)
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(library.first?.title == "Fake second")
    }

    @Test func aCleanEditorTakesTheOutsideCopyAndItsNextSaveIsAPlainUpdate() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let (saver, editor, store) = try harness.editor(noteId)
        try harness.write.otherDeviceWrites(id, title: "Fake title", html: "<p>Fake theirs</p>")
        harness.source.send(try harness.write.upsertEvent(id))
        await harness.session.engine.settle()

        // What the note screen does: no unsaved words, so show the newer copy.
        #expect(!saver.holdsUnsavedWords)
        let newer = try #require(harness.session.newerCopy(of: noteId, basedOn: store.basedOn, keys: Kit.key()))
        #expect(newer.contentHash == harness.fake.note(id)?.contentHash)
        #expect(!harness.session.isConfirmed(noteId, contentHash: store.basedOn))
        editor.replaceDocument(with: newer.note.note)
        #expect(saver.adoptOutsideVersion(title: newer.note.title, html: newer.note.note.storedHTML))
        store.adopt(contentHash: newer.contentHash)
        #expect(harness.session.isConfirmed(noteId, contentHash: store.basedOn))
        #expect(harness.session.newerCopy(of: noteId, basedOn: store.basedOn, keys: Kit.key()) == nil)

        Kit.typeAtEnd(" fake mine", editor)
        saver.flush(.debounce)
        await harness.session.settle()
        #expect(try harness.store.note(id: noteId)?.syncStatus == "synced")
        #expect(try harness.store.noteConflict(noteId: id) == nil)
        #expect(try Kit.decrypt(try #require(try harness.store.note(id: noteId)), key: Kit.key()).content == "<p>Fake theirs fake mine</p>")
    }

    @Test func adoptingIsRefusedWhileTheScreenHoldsUnsavedWords() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let (saver, editor, _) = try harness.editor(LowercaseUUID(id)!)
        Kit.typeAtEnd(" fake mine", editor)
        #expect(!saver.adoptOutsideVersion(title: "Fake title", html: "<p>Fake theirs</p>"))
        #expect(saver.holdsUnsavedWords)
        #expect(NoteHTMLSerializer.serializeForSave(editor.document) == "<p>Fake start fake mine</p>")
    }

    @Test func aConflictResolvesThroughTheSessionAndThePushSendsTheChoice() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let (saver, editor, _) = try harness.editor(noteId)
        Kit.typeAtEnd(" fake mine", editor)
        try harness.write.otherDeviceWrites(id, title: "Fake title", html: "<p>Fake theirs</p>")
        harness.source.send(try harness.write.upsertEvent(id))
        await harness.session.engine.settle()
        saver.flush(.debounce)
        await harness.session.settle()
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(library.first?.syncState == .conflict)

        let preview = try #require(try harness.session.conflictPreview(noteId: noteId, keys: Kit.key()))
        let token = try #require(preview.token)
        try await harness.session.resolveConflict(noteId: noteId, choice: .local, expected: token, keys: Kit.key())
        await harness.session.settle()
        #expect(try harness.store.noteConflict(noteId: id) == nil)
        let server = try #require(harness.fake.note(id))
        let words = try NoteCipher.decrypt(ciphertext: server.encryptedPayload, iv: server.encryptionIv, noteId: noteId, userId: Kit.testUser, keys: Kit.key())
        #expect(words.content == "<p>Fake start fake mine</p>")
    }

    @Test func aSessionTheServerRefusesIsReported() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.fake.revokeAll(userId: Kit.testUser)
        if let token = harness.write.accessToken { harness.fake.expire(token: token) }
        harness.host.appBecameActive()
        await harness.session.settle()
        #expect(harness.refusals == 1)
    }

    @Test func pullToRefreshRunsAFullSyncFirst() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        try harness.serverNote(title: "Fake late")
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true).get()
        #expect(harness.session.fullSyncRuns == runs + 1)
        #expect(library.map(\.title) == ["Fake late"])
    }

    @Test func aLockKeepsTheDatabaseForTheNextUnlock() async throws {
        let harness = try await HostHarness()
        try harness.serverNote()
        await harness.unlockAndSettle()
        harness.lock()
        #expect(!harness.files().isEmpty)
        await harness.unlockAndSettle()
        #expect(try harness.store.counts().notes == 1)
    }

    @Test func theDatabaseFolderIsExcludedFromBackup() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let file = harness.store.databaseURL
        for url in [file, file.deletingLastPathComponent(), harness.directory] {
            let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true, "\(url.lastPathComponent)")
        }
        // File protection (`completeUntilFirstUserAuthentication`) is set on iOS only and
        // is not enforced on the simulator: a device check (docs/setup/ios-build.md).
    }
}
