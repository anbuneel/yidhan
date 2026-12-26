import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-4: conflict previews and resolution. Tests are named after the web tests they
// mirror where there is one (`useSyncEngine.test.ts` 'resolveConflict hard-delete
// handling', `encryptedNotes.test.ts`, `syncEngine.queue.test.ts`). Every id, title and
// body is fake; the versions are real ciphertext under a test key.

@Suite("Conflicts: where a resolve should not fire")
struct SyncConflictShouldNotFireTests {
    // Review finding 1 on #350: a resolve acted on whatever conflict was stored, not the
    // one the reader saw. A realtime delete replaced an open content conflict; "Keep
    // this" on the other device's card then accepted the deletion with no copy, and
    // both versions were gone.
    @Test(arguments: [NoteConflictChoice.server, .local])
    func aResolveRefusesWhenARealtimeDeleteReplacedTheConflictShown(choice: NoteConflictChoice) async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let shown = try #require(try h.store.conflictPreview(noteId: LowercaseUUID(id)!, keys: Kit.key(), keysUserId: Kit.testUser))
        let token = try #require(shown.token)
        #expect(!shown.isDeleteConflict)

        h.fake.otherDeviceDeletes(id)
        #expect(try h.store.applyRealtimeNoteDelete(id: id, at: h.clock) == .conflictRecorded)
        let before = try h.storeSnapshot()

        #expect(throws: ConflictResolveError.conflictChanged) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: choice, expected: token, keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        }
        #expect(try h.storeSnapshot() == before)
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
        #expect(try h.otherNotes(than: [id]).isEmpty)
        // A fresh preview shows the deletion, and a resolve with its token goes ahead.
        let fresh = try #require(try h.store.conflictPreview(noteId: LowercaseUUID(id)!, keys: Kit.key(), keysUserId: Kit.testUser))
        #expect(fresh.isDeleteConflict)
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .both, expected: try #require(fresh.token), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
    }

    @Test func aResolveRefusesWhenThisDevicesVersionChangedSinceThePreview() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let token = try #require(try h.store.conflictPreview(noteId: LowercaseUUID(id)!, keys: Kit.key(), keysUserId: Kit.testUser)?.token)
        try h.edit(id, title: "Fake local title", html: "<p>Fake newer local words</p>")
        #expect(throws: ConflictResolveError.conflictChanged) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: token, keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        }
        #expect(try h.decrypted(id).content == "<p>Fake newer local words</p>")
        #expect(try h.otherNotes(than: [id]).isEmpty)
    }

    // Review finding 6 on #350.
    @Test func aPreviewWithAWipedKeyIsRefused() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.deleteConflict()
        let wiped = Kit.key()
        wiped.wipe()
        #expect(throws: ConflictResolveError.locked) {
            try h.store.conflictPreview(noteId: LowercaseUUID(id)!, keys: wiped, keysUserId: Kit.testUser)
        }
    }

    @Test func resolvingTwiceMakesOneCopy() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let first = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(first.copyCreated)
        #expect(throws: ConflictResolveError.noConflict) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        }
        #expect(try h.otherNotes(than: [id]).count == 1)
    }

    // encryptedNotes: 'reuses the conflict copy when a failed resolution is retried'
    @Test func aCrashAfterTheCopyLeavesTheConflictOpenAndTheRetryMakesNoSecondCopy() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        struct Crash: Error {}
        h.store.afterSavingConflictCopy = { throw Crash() }
        #expect(throws: Crash.self) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        }
        #expect(try h.store.noteConflict(noteId: id) != nil)
        #expect(try h.local(id).syncStatus == "conflict")
        let copies = try h.otherNotes(than: [id])
        #expect(copies.count == 1)
        let copy = try #require(copies.first)
        #expect(try StoreTestKit.decrypt(copy, key: Kit.key()).content == "<p>Fake other words</p>")

        h.store.afterSavingConflictCopy = nil
        let retry = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(!retry.copyCreated)
        #expect(retry.copyId == copy.id)
        #expect(try h.otherNotes(than: [id]).map(\.id) == [copy.id])
        #expect(try h.queueSnapshot().filter { $0.entityId == copy.id }.count == 1)
        #expect(try h.store.noteConflict(noteId: id) == nil)
    }

    @Test func aRetryKeepsACopyEditedSinceTheCrash() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        struct Crash: Error {}
        h.store.afterSavingConflictCopy = { throw Crash() }
        _ = try? h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let copy = try #require(try h.otherNotes(than: [id]).first)
        try h.edit(copy.id, title: "Fake edited copy", html: "<p>Fake edited copy words</p>")
        h.store.afterSavingConflictCopy = nil
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(try h.decrypted(copy.id).content == "<p>Fake edited copy words</p>")
    }

    @Test func choosingThisDevicesVersionDoesNotConflictAgainOnTheNextPush() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let result = try await h.runDrain()
        #expect(result.conflicts == 0)
        #expect(result.processed == 2) // The update and the copy's create.
        let local = try h.local(id)
        #expect(local.syncStatus == "synced")
        #expect(h.fake.note(id)?.contentHash == local.contentHash)
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
        #expect(try h.store.noteConflict(noteId: id) == nil)
    }

    @Test func choosingThisDevicesVersionStillConflictsWhenTheServerMovedAgain() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        try h.otherDeviceWrites(id, html: "<p>Fake third device words</p>")
        let result = try await h.runDrain()
        #expect(result.conflicts == 1)
        #expect(h.fake.note(id)?.contentHash != (try h.local(id)).contentHash)
    }

    @Test func choosingTheOtherVersionLosesNoLocalWordsTheyAreTheCopy() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let copyId = try #require(resolution.copyId)
        #expect(try h.decrypted(copyId).title == "Fake local title (conflict copy)")
        #expect(try h.decrypted(copyId).content == "<p>Fake local words</p>")
        #expect(try h.decrypted(id).content == "<p>Fake other words</p>")
        #expect(try h.local(id).syncStatus == "synced")
        // Nothing is queued for the original; the copy's create is.
        #expect(try h.queueSnapshot().map(\.entityId) == [copyId])
        try await h.runDrain()
        #expect(h.fake.note(copyId) != nil)
    }

    @Test func aVersionThatWillNotOpenIsNeverSavedOverAndNeverBecomesAnEmptyCopy() async throws {
        // The other device's version is under a key this device does not hold.
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict(otherKey: Kit.key(99))
        let preview = try #require(try h.store.conflictPreview(noteId: LowercaseUUID(id)!, keys: Kit.key(), keysUserId: Kit.testUser))
        #expect(preview.server == .locked)
        #expect(!preview.allows(.local))
        let before = try h.storeSnapshot()
        #expect(throws: ConflictResolveError.versionLocked) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        }
        #expect(try h.storeSnapshot() == before)

        // Keeping the locked version stores it as the server holds it; this device's
        // words are the copy.
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(try h.local(id).encryptedPayload == h.fake.note(id)?.encryptedPayload)
        let copyId = try #require(resolution.copyId)
        #expect(try h.decrypted(copyId).content == "<p>Fake local words</p>")
    }

    @Test func thisDevicesVersionThatWillNotOpenIsNeverCopiedOrQueued() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        // Opened with a key that does not open this device's version.
        let before = try h.storeSnapshot()
        for choice in NoteConflictChoice.allCases {
            #expect(throws: ConflictResolveError.versionLocked) {
                try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: choice, expected: try h.token(id), keys: Kit.key(42), keysUserId: Kit.testUser, at: h.clock)
            }
        }
        #expect(try h.storeSnapshot() == before)
    }

    @Test func aResolveDoesNotMoveThePullCursorAndTheNextPullReadsTheNoteAgain() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        try await h.pull() // Skips the note in conflict; the cursor stops below it.
        let cursor = try #require(try h.cursorRow("notes"))
        let serverRow = try #require(h.fake.note(id))
        let serverAt = try #require(ServerTimestamp.milliseconds(serverRow.updatedAt))
        #expect(cursor < serverAt)
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(try h.cursorRow("notes") == cursor)

        // Another device writes again after the resolve: the next pull reads the note
        // from the same cursor and applies it.
        try h.otherDeviceWrites(id, html: "<p>Fake later words</p>")
        h.fake.clearLog()
        let pull = try await h.pull()
        #expect(pull.pulledNotes >= 1)
        #expect(try h.decrypted(id).content == "<p>Fake later words</p>")
    }

    @Test func aResolveForAnAccountThatMayNotEditOrWithAWipedKeyWritesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let before = try h.storeSnapshot()
        let wiped = Kit.key()
        wiped.wipe()
        #expect(throws: ConflictResolveError.locked) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: wiped, keysUserId: Kit.testUser, at: h.clock)
        }
        #expect(throws: ConflictResolveError.locked) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.otherUser, at: h.clock)
        }
        h.store.schemaGate.update(.databaseBehind(appliedVersion: 0, requiredVersion: 1))
        #expect(throws: LocalNoteDatabase.Failure.databaseBehind(appliedVersion: 0, requiredVersion: 1)) {
            try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        }
        #expect(try h.storeSnapshot() == before)
    }

    @Test func aResolveRunsAfterAPushInFlightNeverInsideIt() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let engine = try h.engine()
        let other = try h.createNote(title: "Fake unrelated", html: "<p>Fake unrelated words</p>")
        let held = h.fake.hold { $0.method == "POST" && $0.table == "notes" }
        let push = Task { try await engine.processQueue() }
        await held.untilArrived()
        let resolve = Task { try await engine.resolveConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(try h.store.noteConflict(noteId: id) != nil)
        held.open()
        _ = try await push.value
        _ = try await resolve.value
        #expect(try h.store.noteConflict(noteId: id) == nil)
        #expect(try h.local(other).syncStatus == "synced")
    }

    @Test func aStopBeforeAQueuedResolveRunsWritesNothing() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let engine = try h.engine()
        try h.createNote()
        let held = h.fake.hold { $0.method == "POST" && $0.table == "notes" }
        let push = Task { try await engine.processQueue() }
        await held.untilArrived()
        let resolve = Task { try await engine.resolveConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser) }
        try await Task.sleep(for: .milliseconds(20))
        engine.stop()
        held.open()
        _ = try? await push.value
        await #expect(throws: (any Error).self) { try await resolve.value }
        #expect(try h.store.noteConflict(noteId: id) != nil)
        #expect(try h.otherNotes(than: [id]).count == 1) // The note created above, no copy.
    }
}

@Suite("Conflicts: a drain while a delete conflict is open")
struct SyncDeleteConflictDrainTests {
    // Codex finding on #350: a queued pin, trash or restore whose patch finds no row
    // rebuilt the note from the local copy, so the drain undid the other device's
    // delete before the user chose. It is held until the conflict is resolved.
    @Test func aQueuedPinDoesNotRecreateANoteDeletedOnAnotherDevice() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote(title: "Fake title", html: "<p>Fake words</p>")
        try await h.runDrain()
        let pin = try SyncKit.pin(h.store, noteId: id)
        h.fake.otherDeviceDeletes(id)
        #expect(try h.store.applyRealtimeNoteDelete(id: id, at: h.clock) == .conflictRecorded)

        let result = try await h.runDrain()
        #expect(result.processed == 0)
        #expect(h.fake.note(id) == nil)
        #expect(try SyncKit.entry(h.store, pin) != nil)
        #expect(try h.store.noteConflict(noteId: id)?.serverDeleted == true)

        // Accepting the deletion removes the held write; the note stays gone.
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(try h.queueSnapshot().isEmpty)
        try await h.runDrain()
        #expect(h.fake.note(id) == nil)
    }

    @Test func aRetriedCreateDoesNotRecreateANoteDeletedOnAnotherDevice() async throws {
        let h = try await WriteHarness.make()
        // The create landed, its reply was lost, and another device then deleted it.
        let id = try h.createNote(title: "Fake title", html: "<p>Fake words</p>")
        #expect(try h.store.applyRealtimeNoteDelete(id: id, at: h.clock) == .conflictRecorded)

        let result = try await h.runDrain()
        #expect(result.processed == 0)
        #expect(h.fake.note(id) == nil)
        #expect(try h.queueSnapshot().map(\.operation) == ["create"])

        // Restoring sends it.
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        try await h.runDrain()
        #expect(h.fake.note(id) != nil)
        #expect(try h.local(id).syncStatus == "synced")
    }
}

@Suite("Conflicts: no write goes out while a conflict is open")
struct SyncConflictHoldTests {
    /// A pin touches no words, so it goes out, and the note stays in conflict with both
    /// versions kept (`DECISIONS.md`, 2026-12-26). This device's words are not sent.
    @Test func aPinDuringAContentConflictGoesOutAndTheConflictStays() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let noteId = LowercaseUUID(id)!
        #expect(try h.store.setPinned(noteId: noteId, pinned: true, at: h.clock))
        let shown = try h.token(id)
        let words = try #require(h.fake.note(id)).contentHash
        h.fake.clearLog()
        #expect(try await h.runDrain().processed == 1)
        let server = try #require(h.fake.note(id))
        #expect(server.pinned && server.contentHash == words)
        #expect(h.fake.restRequests.filter { $0.method != "GET" }.allSatisfy { Set($0.bodyObject?.keys.map { $0 } ?? []) == ["pinned"] })
        #expect(try h.store.queueEntries().isEmpty)

        let local = try h.local(id)
        #expect(local.syncStatus == "conflict" && local.pinned)
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
        let kept = try #require(try h.store.noteConflict(noteId: id))
        #expect(kept.serverPinned && kept.serverContentHash == words && kept.serverUpdatedAtRaw == server.updatedAt)
        // The versions on screen are the same two, so a choice made from them stands.
        #expect(try h.token(id) == shown)

        // The other version is chosen: the pin is not undone by it.
        try h.store.resolveNoteConflict(noteId: noteId, choice: .server, expected: shown, keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(try h.local(id).pinned)
        #expect(try h.decrypted(id).content == "<p>Fake other words</p>")
        #expect(try h.otherNotes(than: [id]).count == 1, "this device's words are the copy")
    }

    /// A third set of words was on the server when the pin arrived. The kept version
    /// follows them: they are shown, a choice made from the old ones is refused, and
    /// choosing this device's version makes a copy of them.
    @Test func aPinThatMeetsThirdWordsKeepsThemInTheConflict() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let noteId = LowercaseUUID(id)!
        let shown = try h.token(id)
        try h.otherDeviceWrites(id, html: "<p>Fake third words</p>")
        #expect(try h.store.setPinned(noteId: noteId, pinned: true, at: h.clock))
        try await h.runDrain()
        #expect(try h.local(id).syncStatus == "conflict")
        #expect(throws: ConflictResolveError.conflictChanged) {
            try h.store.resolveNoteConflict(noteId: noteId, choice: .local, expected: shown, keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        }
        try h.store.resolveNoteConflict(noteId: noteId, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        try await h.runDrain()
        let copy = try #require(try h.otherNotes(than: [id]).first)
        #expect(try StoreTestKit.decrypt(copy, key: Kit.key()).content == "<p>Fake third words</p>")
        #expect(h.fake.note(id)?.contentHash == (try h.local(id)).contentHash)
        #expect(h.fake.note(id)?.pinned == true)
    }

    @Test func aTrashAndARestoreDuringAContentConflictGoOutAndTheConflictStays() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let noteId = LowercaseUUID(id)!
        #expect(try h.store.moveToTrash(noteId: noteId, at: h.clock))
        try await h.runDrain()
        #expect(h.fake.note(id)?.deletedAt != nil)
        #expect(try h.store.noteConflict(noteId: id)?.serverDeletedAt != nil)
        #expect(try h.local(id).syncStatus == "conflict")
        #expect(throws: NoteMutationRefusal.noteInConflict) { try h.store.deletePermanently(noteId: noteId, at: h.clock) }

        #expect(try h.store.restoreFromTrash(noteId: noteId, at: h.clock))
        try await h.runDrain()
        #expect(try #require(h.fake.note(id)).deletedAt == nil)
        #expect(try h.store.noteConflict(noteId: id)?.serverDeletedAt == nil)
        #expect(try h.local(id).syncStatus == "conflict")
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
    }

    // Review finding 2 on #350: once the row was gone, a queued pin rebuilt the note and
    // marked it synced, leaving the conflict record on a synced note.
    @Test func aPinDuringAContentConflictNeverPutsBackANoteDeletedOnTheOtherDevice() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let noteId = LowercaseUUID(id)!
        #expect(try h.store.setPinned(noteId: noteId, pinned: true, at: h.clock))
        h.fake.otherDeviceDeletes(id)
        #expect(try await h.runDrain().conflicts == 1)
        #expect(h.fake.note(id) == nil)
        #expect(try h.local(id).syncStatus == "conflict")
        #expect(try h.store.noteConflict(noteId: id)?.serverDeleted == true)
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")

        // The reader brings it back, with the pin.
        try h.store.resolveNoteConflict(noteId: noteId, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        try await h.runDrain()
        #expect(h.fake.note(id)?.pinned == true)
    }

    /// Another device deletes the note between the pin and the read after it. The kept
    /// version is gone, so the conflict says so.
    @Test func aNoteDeletedRightAfterAPinBecomesADeleteConflict() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        #expect(try h.store.setPinned(noteId: LowercaseUUID(id)!, pinned: true, at: h.clock))
        h.fake.beforeHandling = { [weak fake = h.fake] request in
            guard request.method == "GET", request.table == "notes", let fake, fake.note(id)?.pinned == true else { return }
            fake.otherDeviceDeletes(id)
        }
        #expect(try await h.runDrain().conflicts == 1)
        #expect(h.fake.note(id) == nil)
        #expect(try h.local(id).syncStatus == "conflict")
        #expect(try h.store.noteConflict(noteId: id)?.serverDeleted == true)
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
    }

    /// The pin landed and the read after it failed: it is sent again, and is still only
    /// a pin.
    @Test func aPinWhoseReadBackFailsIsSentAgain() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        #expect(try h.store.setPinned(noteId: LowercaseUUID(id)!, pinned: true, at: h.clock))
        h.fake.script(.failure(URLError(.networkConnectionLost))) { $0.method == "GET" && $0.table == "notes" }
        #expect(try await h.runDrain().failed == 1)
        #expect(try h.store.noteConflict(noteId: id)?.serverPinned == false)
        #expect(try await h.runDrain().processed == 1)
        #expect(try h.store.noteConflict(noteId: id)?.serverPinned == true)
        #expect(try h.local(id).syncStatus == "conflict")
    }

    // Review finding 3 on #350: the hold failed as retryable after its requests, so five
    // drains blocked the entry and each reported an error.
    @Test func aHeldWriteStaysAsItWasThroughFiveDrainsAndLaterWorkStillGoesOut() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.deleteConflict()
        let pin = try SyncKit.pin(h.store, noteId: id)
        let before = try #require(try SyncKit.entry(h.store, pin))
        h.fake.clearLog()
        for round in 1...5 {
            let other = try h.createNote(title: "Fake other \(round)", html: "<p>Fake other words</p>")
            let result = try await h.runDrain()
            #expect(result.errors.isEmpty)
            #expect(result.failed == 0 && result.blocked == 0)
            #expect(result.heldForConflict >= 1)
            #expect(try h.local(other).syncStatus == "synced")
        }
        #expect(try SyncKit.entry(h.store, pin) == before)
        #expect(!h.fake.restRequests.contains { $0.rawQuery.contains(id) || (($0.bodyObject?["id"] as? String) == id) })
        #expect(try h.store.queueCounts().blocked == 0)
    }

    @Test func aHeldWriteIsNeverBlockedAsStale() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.deleteConflict()
        let pin = try SyncKit.pin(h.store, noteId: id)
        try SyncKit.setEntry(h.store, pin, retryCount: 3, createdAt: h.clock.addingTimeInterval(-3 * 86_400))
        try await h.runDrain()
        #expect(try SyncKit.entry(h.store, pin)?.status == "pending")
    }
}

@Suite("Conflicts: previews and resolution")
struct SyncConflictTests {
    @Test func aPreviewDecryptsBothVersionsInMemory() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let preview = try #require(try h.store.conflictPreview(noteId: LowercaseUUID(id)!, keys: Kit.key(), keysUserId: Kit.testUser))
        #expect(preview.local == .opened(title: "Fake local title", content: "<p>Fake local words</p>"))
        #expect(preview.server == .opened(title: "Fake other title", content: "<p>Fake other words</p>"))
        #expect(!preview.isDeleteConflict)
        let serverRow = try #require(h.fake.note(id))
        #expect(preview.serverUpdatedAt == ServerTimestamp.milliseconds(serverRow.updatedAt))
        #expect(NoteConflictChoice.allCases.allSatisfy(preview.allows))
        #expect(try h.store.conflictPreview(noteId: LowercaseUUID(SyncKit.id())!, keys: Kit.key(), keysUserId: Kit.testUser) == nil)
    }

    // encryptedNotes: 'preserves both encrypted bodies when choosing %s'
    @Test(arguments: [NoteConflictChoice.local, .server])
    func preservesBothEncryptedBodies(choice: NoteConflictChoice) async throws {
        let h = try await WriteHarness.make()
        let long = String(repeating: "L", count: 200), other = String(repeating: "R", count: 200)
        let id = try await h.contentConflict(mine: (long, "<p>Fake local words</p>"), other: (other, "<p>Fake other words</p>"))
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: choice, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let copyId = try #require(resolution.copyId)
        let copy = try h.decrypted(copyId)
        let original = try h.decrypted(id)
        #expect([copy.content, original.content].sorted() == ["<p>Fake local words</p>", "<p>Fake other words</p>"])
        #expect(copy.title.hasSuffix("(conflict copy)"))
        #expect(copy.title.utf16.count == 200)
    }

    // The other device edited the note, then faded it. The version chosen here is in the
    // library, so the note stays there, on this device and on the server.
    @Test func keepingThisDevicesVersionKeepsTheNoteOutOfFadedNotes() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict(otherFades: true)
        #expect(h.fake.note(id)?.deletedAt != nil)
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        try await h.runDrain()
        #expect(h.fake.violations.isEmpty)
        #expect(try #require(h.fake.note(id)).deletedAt == nil)
        #expect(try h.local(id).deletedAt == nil)
        #expect(try h.local(id).syncStatus == "synced")
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
    }

    // The other way round: a note faded here stays faded when its version is chosen.
    @Test func keepingThisDevicesFadedVersionKeepsItFaded() async throws {
        let h = try await WriteHarness.make()
        let id = try h.createNote(title: "Fake first title", html: "<p>Fake first words</p>")
        try await h.runDrain()
        try h.otherDeviceWrites(id)
        try h.edit(id, title: "Fake local title", html: "<p>Fake local words</p>")
        // Faded before the conflict is found: a note in conflict cannot be faded.
        #expect(try h.store.moveToTrash(noteId: LowercaseUUID(id)!, at: h.clock))
        try await h.runDrain()
        #expect(try h.local(id).syncStatus == "conflict")
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        try await h.runDrain()
        #expect(try #require(h.fake.note(id)).deletedAt != nil)
        #expect(try h.local(id).deletedAt != nil)
    }

    // useSyncEngine: 'replaces stale writes with only the selected local version while
    // offline'
    @Test func keepingThisDevicesVersionReplacesQueuedContentWritesWithOneUpdate() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        try h.edit(id, title: "Fake local title", html: "<p>Fake newest local words</p>")
        let pin = try SyncKit.pin(h.store, noteId: id)
        try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let entries = try h.queueSnapshot().filter { $0.entityId == id }
        #expect(entries.map(\.operation).sorted() == ["pin", "update"])
        #expect(entries.contains { $0.clientMutationId == pin })
        let update = try #require(entries.first { $0.operation == "update" })
        let payload = try #require(try JSONSerialization.jsonObject(with: Data(update.payload.utf8)) as? [String: Any])
        #expect(payload["content_hash"] as? String == (try h.local(id)).contentHash)
        #expect(payload["title"] as? String == "")
        #expect(try h.local(id).syncStatus == "pending")
    }

    // useSyncEngine: 'atomically retires stale note writes when accepting the server
    // version'
    @Test func keepingTheOtherVersionRetiresEveryQueuedNoteWriteButKeepsLinkWrites() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        try SyncKit.pin(h.store, noteId: id)
        let tag = h.serverTag()
        try h.seedSyncedTag(tag)
        let link = try SyncKit.addTag(h.store, noteId: id, tagId: tag)
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let entries = try h.queueSnapshot()
        let copyId = try #require(resolution.copyId)
        #expect(entries.filter { $0.entityType == "note" }.map(\.entityId) == [copyId])
        #expect(entries.contains { $0.clientMutationId == link })
        let local = try h.local(id)
        let server = try #require(h.fake.note(id))
        #expect(local.syncStatus == "synced")
        #expect(local.contentHash == server.contentHash)
        #expect(local.confirmedContentHash == server.contentHash)
        #expect(local.serverUpdatedAtRaw == server.updatedAt)
    }

    // useSyncEngine: 'retires original writes while keeping only the new copy write for
    // both'
    @Test func keepingBothCopiesThisDevicesVersionAsCopyAndKeepsTheOther() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .both, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let copyId = try #require(resolution.copyId)
        #expect(try h.decrypted(copyId).title == "Fake local title (copy)")
        #expect(try h.decrypted(copyId).content == "<p>Fake local words</p>")
        #expect(try h.decrypted(id).content == "<p>Fake other words</p>")
        #expect(try h.queueSnapshot().map(\.entityId) == [copyId])
    }

    // useSyncEngine: 'requeues a hard-deleted note as a create when keeping the local
    // version offline'
    @Test func restoringADeletedNoteQueuesACreateWithItsLinksAndTheDrainRecreatesIt() async throws {
        let h = try await WriteHarness.make()
        let tag = SyncKit.id()
        let id = try await h.deleteConflict(withTag: tag)
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(resolution.copyId == nil)
        let entries = try h.queueSnapshot()
        #expect(entries.map(\.operation) == ["create", "add_tag"])
        #expect(try h.local(id).syncStatus == "pending")
        #expect(try h.local(id).deletedAt == nil)
        try await h.runDrain()
        #expect(h.fake.note(id)?.contentHash == (try h.local(id)).contentHash)
        #expect(h.fake.noteTags.contains { $0.noteId == id && $0.tagId == tag })
        #expect(try h.local(id).syncStatus == "synced")
        #expect(try h.decrypted(id).content == "<p>Fake local words</p>")
    }

    // useSyncEngine: 'fully removes the original note when keeping the deleted server
    // version'
    @Test func acceptingADeletionRemovesTheNoteItsLinksAndItsQueuedWritesWithNoCopy() async throws {
        let h = try await WriteHarness.make()
        let tag = SyncKit.id()
        let id = try await h.deleteConflict(withTag: tag)
        try SyncKit.addTag(h.store, noteId: id, tagId: SyncKit.id())
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .server, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        #expect(resolution.copyId == nil)
        #expect(try h.store.note(id: LowercaseUUID(id)!) == nil)
        #expect(try h.localLinks().isEmpty)
        #expect(try h.queueSnapshot().isEmpty)
        #expect(try h.store.noteConflict(noteId: id) == nil)
    }

    // useSyncEngine: 'creates a copy and removes the deleted original when keeping both
    // after a hard delete'
    @Test func keepingACopyAfterADeletionCopiesThenRemovesTheOriginal() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.deleteConflict()
        let resolution = try h.store.resolveNoteConflict(noteId: LowercaseUUID(id)!, choice: .both, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser, at: h.clock)
        let copyId = try #require(resolution.copyId)
        #expect(try h.decrypted(copyId).content == "<p>Fake local words</p>")
        #expect(try h.store.note(id: LowercaseUUID(id)!) == nil)
        #expect(try h.queueSnapshot().map(\.entityId) == [copyId])
    }

    @Test func aDeleteConflictPreviewShowsTheDeletion() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.deleteConflict()
        let preview = try #require(try h.store.conflictPreview(noteId: LowercaseUUID(id)!, keys: Kit.key(), keysUserId: Kit.testUser))
        #expect(preview.isDeleteConflict)
        #expect(preview.server == .deleted)
        #expect(preview.serverUpdatedAt == nil)
        #expect(try h.store.noteConflicts().map(\.noteId) == [id])
    }

    @Test func aVersionThreeFileUpgradesAndKeepsItsConflictRows() throws {
        let directory = StoreTestKit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let userDirectory = directory.appendingPathComponent(Kit.testUser.value, isDirectory: true)
        try FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        let url = userDirectory.appendingPathComponent("notes.sqlite")
        let noteId = "0a0b0c0d-1111-4222-8333-000000000004"
        do {
            let queue = try DatabaseQueue(path: url.path)
            try StoreSchema.migrator.migrate(queue, upTo: "3-pull-cursors")
            try queue.write { db in
                try db.execute(sql: """
                    INSERT INTO noteConflicts (noteId, serverUpdatedAtRaw, serverPinned, serverDeletedAt, serverDisplayUpdatedAt,
                      serverEncryptedPayload, serverEncryptionIv, serverEncryptionVersion, serverContentHash, detectedAt)
                    VALUES (?, '2026-12-14T03:00:00.1+00:00', 1, NULL, NULL, 'Y2lwaGVy', 'aXY=', 1, 'aGFzaA==', 7)
                    """, arguments: [noteId])
            }
        }
        let store = try StoreTestKit.open(directory)
        let conflict = try #require(try store.noteConflict(noteId: noteId))
        #expect(!conflict.serverDeleted)
        #expect(conflict.serverPinned)
        #expect(conflict.serverUpdatedAtRaw == "2026-12-14T03:00:00.1+00:00")
        #expect(conflict.serverEncryptedPayload == "Y2lwaGVy")
        #expect(conflict.serverContentHash == "aGFzaA==")
        #expect(conflict.detectedAt == 7)
        #expect(try store.hydrationStatus() == nil)
        // The table refuses a content conflict without its server fields, and a delete
        // conflict that carries them.
        #expect(throws: (any Error).self) {
            try store.queue.write { db in
                try db.execute(sql: "INSERT INTO noteConflicts (noteId, serverDeleted, serverPinned, detectedAt) VALUES (?, 0, 0, 1)", arguments: [SyncKit.id()])
            }
        }
        #expect(throws: (any Error).self) {
            try store.queue.write { db in
                try db.execute(sql: "INSERT INTO noteConflicts (noteId, serverDeleted, serverPinned, serverEncryptedPayload, detectedAt) VALUES (?, 1, 0, 'eA==', 1)", arguments: [SyncKit.id()])
            }
        }
    }
}
