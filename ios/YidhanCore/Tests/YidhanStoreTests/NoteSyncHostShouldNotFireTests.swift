import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-5: the sync wiring, where it must NOT fire. Written before the cases where it
// should (CLAUDE.md, "Test where the feature should not fire").

@MainActor
@Suite("Sync wiring: where it should not fire", .serialized)
struct NoteSyncHostShouldNotFireTests {
    // MARK: Another account

    @Test(arguments: [TestAccountSetting.none, TestAccountSetting(userId: Kit.otherUser)])
    func anotherAccountGetsNoFileNoEngineNoSocketAndNoRequest(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.fake.clearLog()
        #expect(!harness.unlock())
        harness.host.appBecameActive()
        harness.host.appEnteredBackground()
        harness.reachability.report(false)
        harness.reachability.report(true)
        #expect(!harness.host.isOpen(for: Kit.testUser))
        let library = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        #expect(library == .failure(.server))
        try? await Task.sleep(for: .milliseconds(50))

        #expect(harness.host.session == nil)
        #expect(harness.host.opens == 0)
        #expect(harness.partsBuilt.value == 0, "no server, transport or realtime source was built")
        #expect(harness.files().isEmpty, "no database file")
        #expect(harness.source.subscribeCount == 0, "no socket")
        #expect(harness.fake.restRequests.isEmpty, "no request at all")
        #expect(!harness.reachability.isWatching)
        #expect(harness.background.begun == 0)
    }

    @Test func noKeyHeldMeansNoSync() async throws {
        let harness = try await HostHarness()
        // A locked vault, or a recovery unlock whose keys are still held back: the key
        // holder is empty.
        #expect(!harness.host.vaultOpened(userId: Kit.testUser, keyHolder: harness.holder))
        #expect(harness.files().isEmpty)
        #expect(harness.partsBuilt.value == 0)
    }

    @Test func keysForAnotherUserOpenNothing() async throws {
        let harness = try await HostHarness()
        harness.holder.hold(Kit.key(), for: Kit.otherUser)
        #expect(!harness.host.vaultOpened(userId: Kit.testUser, keyHolder: harness.holder))
        #expect(harness.files().isEmpty)
    }

    // MARK: Lock, auto-lock, sign-out mid-sync

    @Test func aLockMidPullSendsNothingAfterItAndAppliesNothing() async throws {
        let harness = try await HostHarness()
        try harness.serverNote()
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" && $0.value("select") == "*" }
        #expect(harness.unlock())
        await held.untilArrived()
        let sentBefore = harness.fake.requests.count
        let session = harness.session

        harness.lock()
        held.open()
        await session.settle()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(harness.fake.requests.count == sentBefore, "no request after the lock")
        #expect(session.syncStopped && session.isClosed)
        #expect(!harness.source.isOpen)
        #expect(harness.host.session == nil)
        // Nothing half-applied: the pull's transaction never ran.
        let reopened = try Kit.open(harness.directory)
        #expect(try reopened.counts().notes == 0)
    }

    @Test func aLockMidPushStopsTheDrainAndLeavesTheEntryQueued() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let (saver, editor, _) = try harness.editor(nil)
        let held = harness.fake.hold { $0.method == "POST" && $0.table == "notes" }
        Kit.typeAtEnd("Fake words", editor)
        #expect(saver.flush(.debounce))
        await held.untilArrived()
        let sentBefore = harness.fake.requests.count
        harness.lock()
        held.open()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(harness.fake.requests.count == sentBefore)
        // The entry is untouched: the next unlock sends it again, and the create checks
        // first, so it lands once.
        let reopened = try Kit.open(harness.directory)
        #expect(try reopened.queueEntries().count == 1)
    }

    @Test func syncHasStoppedBeforeTheNoteScreensLockFlushRunsWithTheKeyStillHeld() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let session = harness.session
        var seen: (stopped: Bool, keyHeld: Bool)?
        // Registered later, as the note screen's flush is.
        let observation = harness.holder.observeWillClear { [holder = harness.holder] in
            seen = (session.syncStopped, holder.keys != nil)
        }
        defer { observation.cancel() }
        harness.holder.clear()
        #expect(seen?.stopped == true, "the engine must stop before the flush, not at close")
        #expect(seen?.keyHeld == true)
        harness.host.vaultClosing()
    }

    @Test func aDrainStartedWhileNoKeyIsHeldIsStillStoppedByClose() async throws {
        // 168-1's gap: `clear()` runs its observers only when a key is held. The host's
        // `vaultClosing` stops the engine whatever the key holder holds.
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let (saver, editor, _) = try harness.editor(nil)
        let held = harness.fake.hold { $0.method == "POST" && $0.table == "notes" }
        Kit.typeAtEnd("Fake words", editor)
        saver.flush(.debounce)
        await held.untilArrived()
        let session = harness.session
        harness.holder.clear()          // observers run: the engine stops
        // A second clear with no key held runs no observer; close must still stop.
        harness.holder.clear()
        harness.host.vaultClosing()
        held.open()
        await session.settle()
        #expect(session.syncStopped && session.isClosed)
        #expect(!session.engine.isSyncInProgress)
    }

    @Test func signOutDuringAFlushLeavesNothingOfTheFirstAccountOnDisk() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let (saver, editor, _) = try harness.editor(nil)
        // The note screen's lock flush, registered after the sync session's stop.
        let observation = harness.holder.observeWillClear { saver.flush(.lock) }
        defer { observation.cancel() }
        let held = harness.fake.hold { $0.method == "POST" && $0.table == "notes" }
        Kit.typeAtEnd("Fake canary words 168-5", editor)
        saver.flush(.debounce)
        await held.untilArrived()
        Kit.typeAtEnd(" and more", editor)

        harness.signOut()
        // The first account's late answer arrives after the sign-out.
        held.open()
        try? await Task.sleep(for: .milliseconds(150))

        #expect(harness.files().isEmpty, "no database, journal or folder: \(harness.files())")
        #expect(harness.holder.isEmpty)
        #expect(harness.host.session == nil)

        // The next unlock, as the next account would, starts from an empty store.
        #expect(harness.unlock())
        #expect(try harness.store.counts() == (notes: 0, queue: 0) || harness.store.counts().queue == 0)
        await harness.session.settle()
        #expect(try harness.store.queueEntries().isEmpty)
        harness.signOut()
    }

    // MARK: Background

    @Test func aBackgroundTaskThatExpiresMidBatchLeavesTheQueueRetryableAndEachWriteLandsOnce() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let first = try SyncKit.createNote(in: harness.store, title: "Fake one", html: "<p>Fake one</p>")
        let second = try SyncKit.createNote(in: harness.store, title: "Fake two", html: "<p>Fake two</p>")
        let held = harness.fake.hold { $0.method == "POST" && $0.table == "notes" }

        harness.host.appEnteredBackground()
        #expect(harness.background.running.count == 1, "the push runs inside a background task")
        await held.untilArrived()
        harness.background.expireAll()
        held.open()
        await harness.session.settle()
        #expect(harness.background.running.isEmpty, "the task ended")
        // Nothing sent is half-recorded, nothing unsent is touched, nothing blocks.
        let queue = try harness.store.queueEntries()
        #expect(!queue.isEmpty)
        #expect(queue.allSatisfy { $0.status == "pending" })

        harness.host.appBecameActive()
        await harness.session.settle()
        #expect(try harness.store.queueEntries().isEmpty)
        let posts = harness.fake.restRequests.filter { $0.method == "POST" && $0.table == "notes" }
        let ids = posts.compactMap { $0.bodyObject?["id"] as? String }
        #expect(ids.filter { $0 == first }.count == 1, "each write lands once")
        #expect(ids.filter { $0 == second }.count == 1)
        #expect(harness.fake.note(first) != nil && harness.fake.note(second) != nil)
    }

    // MARK: Schema

    @Test func aDatabaseBehindTheRequiredVersionGetsNoWritesAndTheAppSaysSo() async throws {
        let harness = try await HostHarness()
        harness.fake.schemaVersion = 0
        _ = try harness.serverNote()
        await harness.unlockAndSettle()
        #expect(harness.session.databaseBehind?.applied == 0)
        #expect(harness.session.databaseBehind?.required == SchemaGuard.requiredVersion)
        #expect(!harness.session.mayEdit)
        #expect(harness.session.newNote() == nil)
        #expect(throws: LocalNoteDatabase.Failure.self) {
            try SyncKit.createNote(in: harness.store)
        }
        harness.session.requestPush()
        await harness.session.settle()
        #expect(harness.writeRequests.isEmpty)
        // No pull either: a pull writes to the local store.
        #expect(!harness.fake.restRequests.contains { $0.table == "notes" })
    }

    @Test func aMissingSchemaTableIsBehindToo() async throws {
        let harness = try await HostHarness()
        harness.fake.schemaVersion = nil
        await harness.unlockAndSettle()
        #expect(harness.session.databaseBehind?.applied == 0)
        #expect(harness.writeRequests.isEmpty)
    }

    // MARK: Triggers

    @Test func twoTriggersAtOnceRunOneSync() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        harness.reachability.report(false)
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" }
        harness.host.appBecameActive()
        harness.reachability.report(true)
        await held.untilArrived()
        harness.host.appBecameActive()
        held.open()
        await harness.until { harness.session.fullSyncRuns > runs && !harness.session.isSyncing }
        await harness.session.settle()
        #expect(harness.session.fullSyncRuns == runs + 1)
    }

    @Test func nothingIsSentWhileTheNetworkWatchSaysOfflineAndTheWriteGainsNoRetry() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.reachability.report(false)
        await harness.until { harness.session.isOffline }
        let sent = harness.fake.requests.count
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake offline words", editor)
        #expect(saver.flush(.debounce))
        harness.host.appBecameActive()
        await harness.session.settle()
        #expect(harness.fake.requests.count == sent, "no request while offline")
        let entry = try #require(try harness.store.queueEntries().first)
        #expect(entry.retryCount == 0 && entry.lastAttemptAt == nil, "no retry, so no back-off")

        // Back online: one full sync sends it at once.
        harness.reachability.report(true)
        await harness.until { harness.store.queueEntriesOrEmpty.isEmpty }
        await harness.session.settle()
        #expect(try harness.store.queueEntries().isEmpty)
        let posts = harness.fake.restRequests.filter { $0.method == "POST" && $0.table == "notes" }
        #expect(posts.count == 1)
    }

    @Test func noRetryTimerFiresAfterALockOrInTheBackground() async throws {
        let harness = try await HostHarness(retryPolicy: RetryPolicy(baseMilliseconds: 40, maxMilliseconds: 40))
        await harness.unlockAndSettle()
        harness.fake.script(.failure(URLError(.timedOut))) { $0.method == "GET" && $0.table == "notes" }
        _ = try SyncKit.createNote(in: harness.store)
        harness.session.requestPush()
        await harness.session.settle()
        let session = harness.session
        let sent = harness.fake.requests.count
        harness.lock()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(session.retryRuns == 0)
        #expect(harness.fake.requests.count == sent)
    }

    @Test func aRefusalDuringAPushIsReportedAndTheWriteIsKept() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.fake.revokeAll(userId: Kit.testUser)
        if let token = harness.write.accessToken { harness.fake.expire(token: token) }
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake unsent words", editor)
        #expect(saver.flush(.debounce))
        await harness.session.settle()
        #expect(harness.refusals == 1, "a save's push must report a refused session")
        let entry = try #require(try harness.store.queueEntries().first)
        #expect(entry.retryCount == 0 && entry.status == "pending", "the write is as it was")
    }

    @Test func aRefusedSessionKeepsUnsentWordsOnDisk() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.fake.script(.failure(URLError(.timedOut))) { $0.method == "GET" && $0.table == "notes" }
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake unsent words", editor)
        saver.flush(.debounce)
        await harness.session.settle()
        // What AppSession does on a refusal: lock and close, no deletion.
        harness.lock()
        #expect(!harness.files().isEmpty)
        let reopened = try Kit.open(harness.directory)
        #expect(try reopened.queueEntries().count == 1)
        #expect(try reopened.counts().notes == 1)
    }

    @Test func anEntryHeldForAConflictDoesNotLoopTheRetryTimer() async throws {
        let harness = try await HostHarness(retryPolicy: RetryPolicy(baseMilliseconds: 10, maxMilliseconds: 10))
        await harness.unlockAndSettle()
        let id = try SyncKit.createNote(in: harness.store)
        let mutation = try SyncKit.mutationId(ofOnlyEntryFor: id, in: harness.store)
        try SyncKit.setEntry(harness.store, mutation, retryCount: 1, lastAttemptAt: Date(timeIntervalSince1970: 1))
        try await harness.store.queue.write { db in
            try db.execute(sql: "INSERT INTO noteConflicts (noteId, serverDeleted, serverPinned, detectedAt) VALUES (?, 1, 0, 1)", arguments: [id])
        }
        harness.session.requestPush()
        await harness.session.settle()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(harness.session.retryRuns == 0, "retries: \(harness.session.retryRuns)")
        #expect(harness.session.pushRuns < 5)
    }

    @Test func savesDuringASyncAskForOnePushAfterIt() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let pushes = harness.session.pushRuns
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" }
        harness.host.appBecameActive()
        await held.untilArrived()
        let (saver, editor, _) = try harness.editor(nil)
        for word in ["a", "b", "c"] {
            Kit.typeAtEnd(word, editor)
            saver.flush(.debounce)
        }
        held.open()
        await harness.session.settle()
        #expect(harness.session.pushRuns == pushes + 1)
    }

    // MARK: The open note

    @Test func anOutsideCopyNeverReplacesUnsavedWordsAConflictIsRecorded() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let (saver, editor, _) = try harness.editor(noteId)
        Kit.typeAtEnd(" fake mine", editor)
        #expect(saver.holdsUnsavedWords)

        // Another device's edit arrives by realtime before the debounce fires.
        try harness.write.otherDeviceWrites(id, title: "Fake title", html: "<p>Fake theirs</p>")
        harness.source.send(try harness.write.upsertEvent(id))
        await harness.session.engine.settle()
        let otherHash = try #require(harness.fake.note(id)?.contentHash)
        #expect(try harness.store.note(id: noteId)?.contentHash == otherHash)

        // The words on screen are still the reader's, and saving them keeps both.
        #expect(NoteHTMLSerializer.serializeForSave(editor.document) == "<p>Fake start fake mine</p>")
        #expect(saver.flush(.debounce))
        let row = try #require(try harness.store.note(id: noteId))
        #expect(row.syncStatus == "conflict")
        #expect(try Kit.decrypt(row, key: Kit.key()).content == "<p>Fake start fake mine</p>")
        let conflict = try #require(try harness.store.noteConflict(noteId: id))
        #expect(conflict.serverContentHash == otherHash)
        // The push holds the write; the other device's words stay on the server.
        await harness.session.settle()
        #expect(harness.fake.note(id)?.contentHash == otherHash)
        #expect(!harness.writeRequests.contains { $0.method == "PATCH" })
    }

    @Test func noNewerCopyIsOfferedForANewNoteAPendingRowOrAConflict() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        #expect(harness.session.newerCopy(of: noteId, basedOn: nil, keys: Kit.key()) == nil, "a new note")
        let (saver, editor, store) = try harness.editor(noteId)
        #expect(harness.session.newerCopy(of: noteId, basedOn: store.basedOn, keys: Kit.key()) == nil, "the same version")
        // Unsaved words, then another device's copy arrives, then the save: a conflict.
        Kit.typeAtEnd(" fake mine", editor)
        try harness.write.otherDeviceWrites(id, title: "Fake title", html: "<p>Fake theirs</p>")
        harness.source.send(try harness.write.upsertEvent(id))
        await harness.session.engine.settle()
        saver.flush(.debounce)
        #expect(try harness.store.note(id: noteId)?.syncStatus == "conflict")
        #expect(harness.session.newerCopy(of: noteId, basedOn: "an-older-hash", keys: Kit.key()) == nil, "never over a conflict")
    }

    @Test func aLockedNoteNeverOpensInTheEditorAndIsNeverQueued() async throws {
        let harness = try await HostHarness()
        let id = SyncKit.id()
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
        let library = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false)
        let note = try #require(try library.get().first)
        #expect(note.decryptionFailed && note.title.isEmpty && note.content.isEmpty)
        #expect(try harness.store.queueEntries().isEmpty)
        #expect(harness.writeRequests.isEmpty)
    }

    @Test func aFailedSaveKeepsTheWordsAndASyncFailureNeverClearsADraft() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let (saver, editor, _) = try harness.editor(nil)
        harness.fake.script(.pgError(500, code: "XX000", message: "fake failure")) { $0.method == "GET" && $0.table == "notes" }
        Kit.typeAtEnd("Fake draft", editor)
        #expect(saver.flush(.debounce))
        await harness.session.settle()
        // The push failed; the saved draft is still the row, and the screen is unchanged.
        #expect(saver.state == .savedLocally)
        #expect(NoteHTMLSerializer.serializeForSave(editor.document) == "<p>Fake draft</p>")
        #expect(try harness.store.queueEntries().count == 1)

        // A save that fails keeps the words on screen.
        Kit.typeAtEnd(" more", editor)
        harness.lock()
        #expect(!saver.flush(.debounce))
        #expect(saver.holdsUnsavedWords)
        #expect(NoteHTMLSerializer.serializeForSave(editor.document) == "<p>Fake draft more</p>")
    }

    @Test func syncedIsNeverClaimedBeforeTheServerConfirmsTheHash() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let (saver, editor, store) = try harness.editor(nil)
        let held = harness.fake.hold { $0.method == "POST" && $0.table == "notes" }
        Kit.typeAtEnd("Fake words", editor)
        saver.flush(.debounce)
        let noteId = saver.note.noteId
        #expect(try !harness.store.isServerConfirmed(noteId: noteId, contentHash: store.basedOn))
        await held.untilArrived()
        // The server has it, but its answer has not come back.
        #expect(try !harness.store.isServerConfirmed(noteId: noteId, contentHash: store.basedOn))
        held.open()
        await harness.session.settle()
        #expect(try harness.store.isServerConfirmed(noteId: noteId, contentHash: store.basedOn))
        #expect(NoteSaveCopy.status(.savedLocally, holdsUnsavedWords: false, serverConfirmed: false) == NoteSaveCopy.savedHere)
    }

    // MARK: The library

    @Test func theLibraryNeverHoldsATrashedNoteOrAnotherUsersRowAndWritesNothing() async throws {
        let harness = try await HostHarness()
        let kept = try harness.serverNote(title: "Fake kept")
        let trashed = try harness.serverNote(title: "Fake trashed")
        await harness.unlockAndSettle()
        try await harness.store.queue.write { db in
            try db.execute(sql: "UPDATE notes SET deletedAt = 1 WHERE id = ?", arguments: [trashed])
        }
        let queueBefore = try harness.store.queueEntries()
        let library = try await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false).get()
        #expect(library.map(\.id.value) == [kept])
        #expect(try harness.store.queueEntries() == queueBefore)

        // Keys for another user decrypt nothing here: the read fails closed.
        let other = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.otherUser, refresh: false)
        #expect(other == .failure(.server))
        let wrongKeys = try? harness.store.localLibrary(keys: Kit.key(), keysUserId: Kit.otherUser)
        #expect(wrongKeys == nil)
    }
}
