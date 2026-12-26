import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-5, second review: each test fails without its fix.

/// A note screen as the registry sees it: an autosaver over an editor session.
@MainActor
final class FakeScreen {
    let saver: NoteAutosaver
    let editor: EditorSession
    private(set) var closed = false

    init(saver: NoteAutosaver, editor: EditorSession) {
        self.saver = saver
        self.editor = editor
    }

    func close() {
        saver.close()
        closed = true
    }
}

@MainActor
extension HostHarness {
    func registry() -> OpenNoteRegistry<FakeScreen> {
        OpenNoteRegistry(session: session, keyHolder: holder, hooks: .init(
            flush: { screen, reason in screen.saver.flush(reason) },
            close: { screen in screen.close() }
        ))
    }

    /// Opens a note through the session into `registry`, as `SyncedNotes` does.
    func open(_ noteId: LowercaseUUID?, in registry: OpenNoteRegistry<FakeScreen>) throws -> FakeScreen {
        let (saver, editor, store) = try editor(noteId)
        let screen = FakeScreen(saver: saver, editor: editor)
        registry.add(saver.note.noteId, model: screen, store: store)
        return screen
    }
}

@MainActor
@Suite("Sync wiring: second review", .serialized)
struct NoteSyncReviewTests {
    // MARK: 1. Decrypted screens go when the key clears

    @Test(arguments: ["lock", "auto-lock", "sign-out"])
    func everyOpenScreenIsSavedThenDroppedWhenTheKeyClears(path: String) async throws {
        // Lock, auto-lock and sign-out all end in `VaultKeyHolder.clear()` (AppSession's
        // `dropEpochWork`); sign-out then deletes the files.
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let registry = harness.registry()
        weak var gone: FakeScreen?
        let noteId: LowercaseUUID
        do {
            let screen = try harness.open(nil, in: registry)
            noteId = screen.saver.note.noteId
            Kit.typeAtEnd("Fake last words", screen.editor)
            gone = screen
        }
        let store = harness.store
        if path == "sign-out" { harness.signOut() } else { harness.lock() }

        #expect(registry.count == 0)
        #expect(registry.isRetired)
        #expect(gone == nil, "a decrypted screen outlived the key")
        if path != "sign-out" {
            let reopened = try Kit.open(harness.directory)
            let row = try #require(try reopened.note(id: noteId))
            #expect(try Kit.decrypt(row, key: Kit.key()).content == "<p>Fake last words</p>", "saved with the key still held")
        }
        _ = store
        // Nothing opens after.
        #expect(registry.model(noteId) == nil)
    }

    // MARK: 2. A database known to be behind stays blocked

    @Test func aFailedReCheckNeverClearsADatabaseKnownToBeBehind() async throws {
        let harness = try await HostHarness()
        harness.fake.schemaVersion = 0
        await harness.unlockAndSettle()
        #expect(harness.session.databaseBehind != nil)
        harness.fake.script(.failure(URLError(.notConnectedToInternet))) { $0.table == "schema_version" }
        harness.session.requestFullSync()
        await harness.session.settle()
        #expect(harness.session.databaseBehind != nil, "an offline re-read cleared the notice")
        #expect(harness.session.schemaGate.blocksWrites)
        #expect(!harness.session.mayEdit)
        #expect(harness.writeRequests.isEmpty)

        // Only a definite answer clears it.
        harness.fake.schemaVersion = 2
        harness.session.requestFullSync()
        await harness.session.settle()
        #expect(harness.session.databaseBehind == nil)
    }

    @Test func aNewSessionStartsBehindWhenTheSharedGateSaysSo() async throws {
        let harness = try await HostHarness()
        harness.fake.schemaVersion = 0
        await harness.unlockAndSettle()
        harness.lock()
        harness.fake.script(.failure(URLError(.notConnectedToInternet))) { $0.table == "schema_version" }
        #expect(harness.unlock())
        #expect(harness.session.databaseBehind != nil, "a new session forgot the database is behind")
        await harness.session.settle()
        #expect(harness.session.databaseBehind != nil)
        #expect(harness.writeRequests.isEmpty)
    }

    // MARK: 4. Pull failures reach the library

    @Test func aPullRefusedForAPlaintextRowFailsTheLibraryClosed() async throws {
        let harness = try await HostHarness()
        try harness.serverNote(title: "Fake fine")
        await harness.unlockAndSettle()
        harness.write.serverNote(title: "Plaintext", content: "<p>Fake plaintext</p>")
        let library = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        #expect(library == .failure(.unsafeData))
        let again = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false)
        #expect(again == .failure(.unsafeData), "it stays closed until a pull finishes clean")
    }

    @Test func aColdUnlockOfflineSaysOfflineNotServer() async throws {
        let harness = try await HostHarness()
        for _ in 0..<20 {
            harness.fake.script(.failure(URLError(.notConnectedToInternet))) { $0.method == "GET" && $0.table != "schema_version" }
        }
        #expect(harness.unlock())
        let library = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false)
        #expect(library == .failure(.offline))
        #expect(harness.session.isOffline)
    }

    @Test func aFailedPullToRefreshSaysSo() async throws {
        let harness = try await HostHarness()
        try harness.serverNote()
        await harness.unlockAndSettle()
        #expect(try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get().count == 1)
        for _ in 0..<20 {
            harness.fake.script(.failure(URLError(.notConnectedToInternet))) { $0.method == "GET" && $0.table != "schema_version" }
        }
        let refreshed = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        #expect(refreshed == .failure(.offline))
    }

    // MARK: 5. A note deleted elsewhere under unsaved words

    @Test func unsavedWordsOnANoteDeletedElsewhereAreKeptAsADeleteConflict() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let registry = harness.registry()
        let screen = try harness.open(noteId, in: registry)
        Kit.typeAtEnd(" fake mine", screen.editor)
        harness.fake.otherDeviceDeletes(id)
        harness.source.send(.noteDeleted(id: id))
        await harness.session.engine.settle()
        #expect(try harness.store.note(id: noteId) == nil, "the realtime delete removed the synced row")

        // The save keeps the words.
        #expect(screen.saver.flush(.debounce), "the save failed for ever")
        let row = try #require(try harness.store.note(id: noteId))
        #expect(row.syncStatus == "conflict")
        #expect(try harness.store.noteConflict(noteId: id)?.serverDeleted == true)
        // A later save and the lock save go to the same row.
        Kit.typeAtEnd(" and more", screen.editor)
        #expect(screen.saver.flush(.debounce))
        Kit.typeAtEnd(" at the lock", screen.editor)
        harness.lock()
        let reopened = try Kit.open(harness.directory)
        let kept = try #require(try reopened.note(id: noteId))
        #expect(try Kit.decrypt(kept, key: Kit.key()).content == "<p>Fake start fake mine and more at the lock</p>")
        // Held: nothing was sent to bring the note back.
        #expect(harness.fake.note(id) == nil)
    }

    @Test(arguments: [NoteConflictChoice.local, .server])
    func theKeptDeleteConflictResolvesBothWays(choice: NoteConflictChoice) async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let (saver, editor, _) = try harness.editor(noteId)
        Kit.typeAtEnd(" fake mine", editor)
        harness.fake.otherDeviceDeletes(id)
        harness.source.send(.noteDeleted(id: id))
        await harness.session.engine.settle()
        #expect(saver.flush(.debounce))
        let preview = try #require(try harness.session.conflictPreview(noteId: noteId, keys: Kit.key()))
        let token = try #require(preview.token)
        try await harness.session.resolveConflict(noteId: noteId, choice: choice, expected: token, keys: Kit.key())
        await harness.session.settle()
        if choice == .local {
            let server = try #require(harness.fake.note(id), "restore did not bring the note back")
            let words = try NoteCipher.decrypt(ciphertext: server.encryptedPayload, iv: server.encryptionIv, noteId: noteId, userId: Kit.testUser, keys: Kit.key())
            #expect(words.content == "<p>Fake start fake mine</p>")
        } else {
            #expect(try harness.store.note(id: noteId) == nil)
            #expect(harness.fake.note(id) == nil)
        }
        #expect(try harness.store.queueEntries().isEmpty)
    }

    // MARK: 6. A note that goes into conflict leaves the open screens

    @Test func aNoteInConflictIsSavedOnceThenClosedAndDropped() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let registry = harness.registry()
        let screen = try harness.open(noteId, in: registry)
        Kit.typeAtEnd(" fake mine", screen.editor)
        try harness.write.otherDeviceWrites(id, title: "Fake title", html: "<p>Fake theirs</p>")
        harness.source.send(try harness.write.upsertEvent(id))
        await harness.session.engine.settle()
        Kit.typeAtEnd(" more", screen.editor)
        #expect(screen.saver.flush(.debounce))
        Kit.typeAtEnd(" last", screen.editor)

        #expect(registry.settleConflicts() == [noteId])
        #expect(screen.closed)
        #expect(registry.model(noteId) == nil)
        let row = try #require(try harness.store.note(id: noteId))
        #expect(try Kit.decrypt(row, key: Kit.key()).content == "<p>Fake start fake mine more last</p>", "saved once, nothing lost")

        // After the reader keeps the other version, no old screen writes over it.
        let preview = try #require(try harness.session.conflictPreview(noteId: noteId, keys: Kit.key()))
        try await harness.session.resolveConflict(noteId: noteId, choice: .server, expected: try #require(preview.token), keys: Kit.key())
        registry.flushAll(.background)
        harness.lock()
        let reopened = try Kit.open(harness.directory)
        let resolved = try #require(try reopened.note(id: noteId))
        #expect(try Kit.decrypt(resolved, key: Kit.key()).content == "<p>Fake theirs</p>")
    }

    @Test func aConflictedScreenWhoseSaveFailsStaysOpenWithItsWords() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let registry = OpenNoteRegistry<FakeScreen>(session: harness.session, keyHolder: harness.holder, hooks: .init(
            flush: { _, _ in false },
            close: { $0.close() }
        ))
        let screen = try harness.open(noteId, in: registry)
        try await harness.store.queue.write { db in
            try db.execute(sql: "UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", arguments: [id])
        }
        #expect(registry.settleConflicts().isEmpty)
        #expect(!screen.closed)
        #expect(registry.model(noteId) === screen)
    }

    // MARK: 7. A background task never stays open

    @Test func aFollowUpThatCannotRunOfflineEndsTheBackgroundTask() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        _ = try SyncKit.createNote(in: harness.store)
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" }
        harness.session.requestPush()
        await held.untilArrived()
        harness.session.requestPush()          // latched behind the running push
        harness.host.appEnteredBackground()
        #expect(harness.background.running.count == 1)
        harness.reachability.report(false)
        await harness.until { harness.session.isOffline }
        held.open()
        await harness.session.settle()
        #expect(harness.background.running.isEmpty, "the background task was left open")
    }

    // MARK: 8. Nothing starts in the background

    @Test func aRetryTimerDoesNotFireInTheBackground() async throws {
        let harness = try await HostHarness(retryPolicy: RetryPolicy(baseMilliseconds: 60, maxMilliseconds: 60))
        await harness.unlockAndSettle()
        harness.fake.script(.failure(URLError(.timedOut))) { $0.method == "GET" && $0.table == "notes" }
        _ = try SyncKit.createNote(in: harness.store)
        harness.session.requestPush()
        await harness.session.settle()
        #expect(try harness.store.queueEntries().first?.lastAttemptAt != nil)
        // The timer is set. The network drops, so going to the background starts no
        // push (which would have cancelled the timer); then the network comes back.
        harness.reachability.report(false)
        await harness.until { harness.session.isOffline }
        harness.host.appEnteredBackground()
        await harness.session.settle()
        harness.reachability.report(true)
        let sent = harness.fake.requests.count
        try? await Task.sleep(for: .milliseconds(200))
        await harness.session.settle()
        #expect(harness.session.retryRuns == 0)
        #expect(harness.fake.requests.count == sent)
    }

    @Test func theNetworkComingBackInTheBackgroundStartsNothingUntilTheForeground() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.reachability.report(false)
        await harness.until { harness.session.isOffline }
        harness.host.appEnteredBackground()
        let runs = harness.session.fullSyncRuns
        harness.reachability.report(true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(harness.session.fullSyncRuns == runs)
        #expect(harness.background.begun == 0)
        harness.host.appBecameActive()
        await harness.until { harness.session.fullSyncRuns > runs }
        await harness.session.settle()
        #expect(harness.session.fullSyncRuns == runs + 1)
    }

    // MARK: 9. Close stops a drain on its own

    @Test func vaultClosingAloneStopsARunningDrain() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        // One entry: entries run side by side, and a send already in flight may finish.
        _ = try SyncKit.createNote(in: harness.store)
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" }
        harness.session.requestPush()
        await held.untilArrived()
        let session = harness.session
        let sent = harness.fake.requests.count
        // No key clear: only the close.
        harness.host.vaultClosing()
        #expect(harness.holder.keys != nil)
        held.open()
        await session.settle()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(harness.fake.requests.count == sent, "the drain went on after close: \(harness.fake.requests.suffix(from: sent).map { "\($0.method) \($0.path) \($0.rawQuery)" })")
        #expect(session.syncStopped && session.isClosed)
    }
}
