import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-4: startup hydration. Tests are named after the web tests they mirror
// (`offlineNotes.test.ts` 'hydration'). Every id and ciphertext is fake.

@Suite("Hydration")
struct SyncHydrationTests {
    // offlineNotes: 'should skip hydration when queued work exists'
    @Test func hydrationIsSkippedWhileAnyWriteIsQueuedAndChangesNothing() async throws {
        for blocked in [false, true] {
            let h = try await WriteHarness.make()
            // One note the server no longer has, one it has a newer copy of, both with
            // a queued write here.
            let gone = try await h.syncedLocalNote()
            let newer = try await h.syncedLocalNote()
            try h.edit(gone, html: "<p>Fake unsynced words one</p>")
            try h.edit(newer, html: "<p>Fake unsynced words two</p>")
            if blocked {
                for entry in try h.queueSnapshot() { try SyncKit.setEntry(h.store, entry.clientMutationId, status: "blocked") }
            }
            h.fake.otherDeviceDeletes(gone)
            try h.otherDeviceWrites(newer, html: "<p>Fake newer server words</p>")
            #expect(try !h.store.needsHydration())
            let before = try h.storeSnapshot()
            h.fake.clearLog()
            #expect(try await h.engine().hydrate() == .skippedQueuedWork)
            #expect(try h.storeSnapshot() == before)
            #expect(h.fake.restRequests.isEmpty)
            #expect(try h.decrypted(gone).content == "<p>Fake unsynced words one</p>")
            #expect(try h.decrypted(newer).content == "<p>Fake unsynced words two</p>")
        }
    }

    // offlineNotes: 'should preserve non-synced local rows during merge hydration'
    @Test func aWriteQueuedWhileHydrationReadsKeepsItsWordsAndItsEntry() async throws {
        let h = try await WriteHarness.make()
        let gone = try await h.syncedLocalNote()
        let newer = try await h.syncedLocalNote()
        h.fake.otherDeviceDeletes(gone)
        try h.otherDeviceWrites(newer, html: "<p>Fake newer server words</p>")
        let puller = try h.puller()
        // The writes land after hydration's reads and before its transaction.
        puller.beforeApplying = {
            try h.edit(gone, html: "<p>Fake words one</p>")
            try h.edit(newer, html: "<p>Fake words two</p>")
        }
        let engine = try SyncEngine(puller: puller, drain: try h.drain())
        guard case .complete = try await engine.hydrate() else {
            Issue.record("Expected a complete hydration")
            return
        }
        #expect(try h.decrypted(gone).content == "<p>Fake words one</p>")
        #expect(try h.decrypted(newer).content == "<p>Fake words two</p>")
        #expect(Set(try h.queueSnapshot().map(\.entityId)) == [gone, newer])
        #expect(try h.local(gone).syncStatus == "pending")
        #expect(try h.local(newer).syncStatus == "pending")
    }

    @Test func aNoteInConflictKeepsBothVersionsThroughHydration() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let before = try h.local(id)
        let record = try h.store.noteConflict(noteId: id)
        guard case .complete = try await h.engine().hydrate() else {
            Issue.record("Expected a complete hydration")
            return
        }
        #expect(try h.local(id).encryptedPayload == before.encryptedPayload)
        #expect(try h.local(id).syncStatus == "conflict")
        #expect(try h.store.noteConflict(noteId: id) == record)
    }

    @Test func hydrationStoresServerRowsAndRemovesSyncedRowsTheServerNoLongerHas() async throws {
        let h = try await WriteHarness.make()
        let kept = try await h.syncedLocalNote()
        let gone = try await h.syncedLocalNote()
        h.fake.otherDeviceDeletes(gone)
        let fresh = h.serverNote()
        try await h.pull() // An earlier pull moved the cursors.
        h.fake.clearLog()
        #expect(try h.store.needsHydration())
        guard case .complete = try await h.engine().hydrate() else {
            Issue.record("Expected a complete hydration")
            return
        }
        // The cursors were reset, so every row is read again.
        let sentinel = SupabaseNoteWriteServer.formEncode(ServerTimestamp.isoString(milliseconds: LocalNoteDatabase.migrationSyncSentinel))
        #expect(h.fake.lines([:]).first == "GET notes?select=*&updated_at=gt.\(sentinel)&order=updated_at.asc%2Cid.asc&limit=1000")
        #expect(try h.store.note(id: LowercaseUUID(gone)!) == nil)
        #expect(try h.local(kept).syncStatus == "synced")
        #expect(try h.local(fresh).syncStatus == "synced")
        #expect(try !h.store.needsHydration())
        #expect(try h.store.hydrationStatus()?.status == .complete)
        #expect(try h.queueSnapshot().isEmpty)
    }

    // offlineNotes: 'should reset hydration metadata after a failed hydration attempt'
    @Test func aFailedReadLeavesHydrationToRunAgainAndDeletesNothing() async throws {
        let h = try await WriteHarness.make()
        let synced = try await h.syncedLocalNote()
        h.fake.otherDeviceDeletes(synced)
        // The note id scan fails, so no deletion may run.
        h.fake.script(.pgError(503, code: "PGRST000", message: "fake outage")) { $0.isPullRead && $0.table == "notes" && $0.value("select") == "id" }
        guard case .incomplete = try await h.engine().hydrate() else {
            Issue.record("Expected an incomplete hydration")
            return
        }
        #expect(try h.store.hydrationStatus()?.status == .never)
        #expect(try h.store.needsHydration())
        #expect(try h.store.note(id: LowercaseUUID(synced)!) != nil)
    }

    @Test func aStopDuringHydrationAppliesNothingAndLeavesItToRunAgain() async throws {
        let h = try await WriteHarness.make()
        let fresh = h.serverNote()
        let engine = try h.engine()
        let held = h.fake.hold { $0.isPullRead && $0.table == "notes" }
        let hydration = Task { try await engine.hydrate() }
        await held.untilArrived()
        engine.stop()
        held.open()
        #expect(try await hydration.value == .stopped)
        #expect(try h.store.note(id: LowercaseUUID(fresh)!) == nil)
        #expect(try h.store.needsHydration())
    }

    @Test func aNewCacheVersionNeedsHydrationAgain() async throws {
        let h = try await WriteHarness.make()
        _ = try await h.engine().hydrate()
        #expect(try !h.store.needsHydration())
        try h.writeDirectly { db in try db.execute(sql: "UPDATE hydration SET cacheVersion = 0") }
        #expect(try h.store.needsHydration())
    }

    @Test func aLockedRowFromHydrationIsStoredAndNeverQueued() async throws {
        let h = try await WriteHarness.make()
        let id = h.serverNote(encryptionVersion: 2)
        _ = try await h.engine().hydrate()
        let read = try NoteCipher.read(try h.local(id).fields, noteId: LowercaseUUID(id)!, userId: Kit.testUser, keys: Kit.key())
        #expect(read == .locked)
        #expect(try h.queueSnapshot().isEmpty)
    }

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test func switchOffHydrationForAnAccountThatMayNotEditWritesNothing() async throws {
        let directory = StoreTestKit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.otherUser, testAccount: Kit.testAccount.withSwitchOff, directory: directory)
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.setHydration(.complete, at: Date()) }
        #expect(try store.hydrationStatus() == nil)
    }

    // Review finding 5 on #350. As on the web, hydration waits while any write is
    // queued, pending or blocked. It must not then wait for a cold launch: the call for
    // launch and foreground hydrates once a sync has emptied the queue.
    @Test func aStoreSkippedForAPendingWriteIsHydratedRightAfterTheSyncThatSendsIt() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        _ = try await engine.hydrate()
        try h.writeDirectly { db in try db.execute(sql: "UPDATE hydration SET cacheVersion = 0") }
        let id = try h.createNote()
        #expect(try !h.store.needsHydration())

        let outcome = try await engine.syncHydratingWhenDue()
        guard case .complete? = outcome.hydration else {
            Issue.record("Expected hydration after the sync, got \(outcome)")
            return
        }
        #expect(try h.local(id).syncStatus == "synced")
        #expect(try h.store.hydrationStatus()?.status == .complete)
        #expect(try !h.store.needsHydration())
    }

    @Test func aStoreSkippedForABlockedWriteIsHydratedOnceThatWriteIsGone() async throws {
        let h = try await WriteHarness.make()
        let engine = try h.engine()
        let id = try h.createNote()
        try SyncKit.setEntry(h.store, try SyncKit.mutationId(ofOnlyEntryFor: id, in: h.store), status: "blocked")
        var outcome = try await engine.syncHydratingWhenDue()
        #expect(outcome.hydration == nil)
        #expect(try h.store.hydrationStatus() == nil)

        // Retry blocked changes, as the reader would: the next call sends it and hydrates.
        try h.store.retryBlockedEntries(at: h.clock)
        outcome = try await engine.syncHydratingWhenDue()
        guard case .complete? = outcome.hydration else {
            Issue.record("Expected hydration once the queue emptied, got \(outcome)")
            return
        }
        #expect(try h.store.hydrationStatus()?.status == .complete)
    }
}
