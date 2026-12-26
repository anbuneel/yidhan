import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The sync writes end to end: the GRDB store, the drain, `ServerSyncTransport` and
// `SupabaseNoteWriteServer` over the fake PostgREST in `WriteServerKit.swift`. Each test
// is named after the web test it mirrors (`src/services/syncEngine.*.test.ts`), or says
// it is iOS only. Each checks the exact requests that went out, and that no body
// carried a column it must not.

@Suite("Sync writes: notes")
struct SyncWriteNoteTests {
    // MARK: Create

    /// queue: "should process a create-note entry successfully".
    @Test func processesACreateNoteEntrySuccessfully() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let local = try h.local(noteId)

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([noteId: "<note>"]) == [
            "GET notes?select=id%2Cupdated_at%2Ccontent_hash&id=eq.<note>",
            "POST notes?select=* Prefer:return=representation Accept:object {content,content_hash,created_at,display_updated_at,encrypted_payload,encryption_iv,encryption_version,id,pinned,title}",
        ])
        let server = try #require(h.fake.note(noteId))
        #expect(server.encryptedPayload == local.encryptedPayload)
        #expect(server.encryptionIv == local.encryptionIv)
        #expect(server.contentHash == local.contentHash)
        #expect(server.createdAt == ServerTimestamp.isoString(milliseconds: local.createdAt))
        #expect(server.displayUpdatedAt == ServerTimestamp.isoString(milliseconds: local.updatedAt))
        let synced = try h.local(noteId)
        #expect(synced.syncStatus == "synced")
        #expect(synced.confirmedContentHash == local.contentHash)
        #expect(synced.serverUpdatedAtRaw == server.updatedAt)
        #expect(synced.lastSyncedAt == ServerTimestamp.milliseconds(server.updatedAt))
        #expect(try h.store.queueEntries().isEmpty)
        #expect(h.fake.violations.isEmpty)
    }

    /// iOS: the web's create idempotency check, after a crash between the send and the
    /// record. The second send finds the row and inserts nothing.
    @Test func aCreateSentTwiceLeavesOneRow() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        struct Crash: Error {}
        h.store.beforeRecordingOutcome = { _ in throw Crash() }
        _ = try await h.runDrain()
        #expect(try h.store.queueEntries().count == 1)

        h.store.beforeRecordingOutcome = nil
        h.fake.clearLog()
        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([noteId: "<note>"]) == ["GET notes?select=id%2Cupdated_at%2Ccontent_hash&id=eq.<note>"])
        #expect(h.fake.notes.count == 1)
        #expect(try h.local(noteId).syncStatus == "synced")
        #expect(try h.store.queueEntries().isEmpty)
    }

    /// iOS: a failed existence check never falls through to an insert.
    @Test func aFailedExistenceCheckNeverInserts() async throws {
        let h = try await WriteHarness.make()
        _ = try h.createNote()
        h.fake.script(.pgError(503, code: "57014", message: "upstream timeout")) { $0.method == "GET" }

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        #expect(h.fake.restRequests.map(\.method) == ["GET"])
        #expect(h.fake.notes.isEmpty)
    }

    /// iOS: a 23505 on a note insert reads the row back. It never runs the tag repair.
    @Test func a23505OnANoteInsertNeverRunsTheTagRepair() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        h.fake.script(.pgError(409, code: "23505", message: "duplicate key")) { $0.method == "POST" && $0.table == "notes" }

        let result = try await h.runDrain()

        #expect(result.blocked == 1)
        #expect(h.fake.lines([noteId: "<note>"]) == [
            "GET notes?select=id%2Cupdated_at%2Ccontent_hash&id=eq.<note>",
            "POST notes?select=* Prefer:return=representation Accept:object {content,content_hash,created_at,display_updated_at,encrypted_payload,encryption_iv,encryption_version,id,pinned,title}",
            "GET notes?select=id%2Cupdated_at%2Ccontent_hash&id=eq.<note>",
        ])
        #expect(!h.fake.restRequests.contains { $0.table == "tags" })
        #expect(try h.store.queueEntries().first?.lastError?.hasPrefix("[23505]") == true)
    }

    /// iOS: the insert landed but row-level security filtered the returned row. A read
    /// confirms it; nothing is marked synced on a guess.
    @Test func aCreateWhoseReturnedRowIsFilteredIsConfirmedByARead() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        h.fake.hideNextReturnedRows = 1

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([noteId: "<note>"]).last == "GET notes?select=updated_at&id=eq.<note>")
        #expect(try h.local(noteId).serverUpdatedAtRaw == h.fake.note(noteId)?.updatedAt)
    }

    // MARK: Update

    /// queue: "filters on the exact updated_at string the read returned and succeeds".
    /// A value with microseconds and an odd offset goes back byte for byte.
    @Test func filtersOnTheExactUpdatedAtStringTheReadReturned() async throws {
        let h = try await WriteHarness.make()
        h.fake.offset = "+05:30"
        let noteId = try h.createNote()
        try await h.runDrain()
        let before = try #require(h.fake.note(noteId)).updatedAt
        #expect(before.hasSuffix("+05:30"))
        #expect(before.split(separator: ".").last?.prefix(6).count == 6)
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        let encoded = SupabaseNoteWriteServer.formEncode(before)
        #expect(encoded.contains("%2B05%3A30"))
        #expect(h.fake.lines([noteId: "<note>"]) == [
            "GET notes?select=*&id=eq.<note>",
            "PATCH notes?id=eq.<note>&updated_at=eq.\(encoded)&select=* Prefer:return=representation Accept:object {content,content_hash,encrypted_payload,encryption_iv,encryption_version,title}",
        ])
        let patch = try #require(h.fake.restRequests.last)
        #expect(patch.value("updated_at") == "eq.\(before)")
        let after = try #require(h.fake.note(noteId))
        #expect(after.contentHash == (try h.local(noteId)).contentHash)
        #expect(try h.local(noteId).serverUpdatedAtRaw == after.updatedAt)
        #expect(try h.local(noteId).syncStatus == "synced")
        #expect(h.fake.violations.isEmpty)
    }

    /// queue: "leaves a first-ever sync with no lastSyncedAt unfiltered".
    @Test func leavesAFirstEverSyncWithNoLastSyncedAtUnfiltered() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let local = try h.local(noteId)
        // The row reached the server some other way; this device never marked it synced.
        h.fake.put(.init(userId: Kit.testUser.value, id: noteId, createdAt: "2026-12-01T00:00:00+00:00", updatedAt: h.fake.nextStamp(), encryptedPayload: local.encryptedPayload, encryptionIv: local.encryptionIv, encryptionVersion: 1, contentHash: local.contentHash))
        try h.writeDirectly { try $0.execute(sql: "DELETE FROM syncQueue") }
        try h.edit(noteId, html: "<p>Fake edit</p>")

        _ = try await h.runDrain()

        #expect(h.fake.lines([noteId: "<note>"]) == [
            "GET notes?select=*&id=eq.<note>",
            "PATCH notes?id=eq.<note>&select=* Prefer:return=representation Accept:object {content,content_hash,encrypted_payload,encryption_iv,encryption_version,title}",
        ])
        #expect(try h.local(noteId).syncStatus == "synced")
    }

    /// conflicts: "should trigger conflict handler when HMAC content_hash differs", and
    /// "refuses the second of two writes over version n and shows both versions".
    @Test func refusesTheSecondOfTwoWritesOverVersionN() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        h.fake.otherDeviceEdits(noteId)
        let serverBefore = try #require(h.fake.note(noteId))
        try h.edit(noteId, html: "<p>Fake edit here</p>")
        let localBefore = try h.local(noteId)
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.conflicts == 1)
        #expect(h.fake.lines([noteId: "<note>"]) == ["GET notes?select=*&id=eq.<note>"])
        #expect(h.fake.note(noteId) == serverBefore)
        let localAfter = try h.local(noteId)
        #expect(localAfter.syncStatus == "conflict")
        #expect(localAfter.encryptedPayload == localBefore.encryptedPayload)
        #expect(localAfter.contentHash == localBefore.contentHash)
        let conflict = try #require(try h.store.noteConflict(noteId: noteId))
        #expect(conflict.serverEncryptedPayload == serverBefore.encryptedPayload)
        #expect(conflict.serverContentHash == serverBefore.contentHash)
        #expect(conflict.serverUpdatedAtRaw == serverBefore.updatedAt)
        #expect(try h.store.queueEntries().isEmpty)
    }

    /// conflicts: "should skip conflict when content_hash matches (timestamp drift only)".
    @Test func skipsConflictWhenContentHashMatches() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Same words on both</p>")
        let local = try h.local(noteId)
        // Another device saved the same words: same hash, newer timestamp.
        h.fake.otherDeviceEdits(noteId, hash: local.contentHash, payload: local.encryptedPayload)
        let moved = try #require(h.fake.note(noteId)).updatedAt
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(result.conflicts == 0)
        #expect(h.fake.restRequests.last?.value("updated_at") == "eq.\(moved)")
        #expect(try h.local(noteId).syncStatus == "synced")
        #expect(try h.store.noteConflict(noteId: noteId) == nil)
    }

    /// iOS: a note the server holds in a format this build cannot open is never written
    /// over.
    @Test func aServerNoteThisDeviceCannotOpenIsNeverOverwritten() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        var row = try #require(h.fake.note(noteId))
        row.encryptionVersion = 2
        h.fake.put(row)
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.blocked == 1)
        #expect(h.fake.restRequests.map(\.method) == ["GET"])
        #expect(h.fake.note(noteId) == row)
    }

    /// conflicts: "fails closed when the pre-write read returns a row with a null hash",
    /// and the plaintext rule: a plaintext server row fails the write closed.
    @Test func failsClosedWhenThePreWriteReadReturnsAnUnencryptedRow() async throws {
        for damage in ["hash", "title"] {
            let h = try await WriteHarness.make()
            let noteId = try h.createNote()
            try await h.runDrain()
            var row = try #require(h.fake.note(noteId))
            if damage == "hash" { row.contentHash = "" } else { row.title = "Fake plaintext" }
            h.fake.put(row)
            try h.edit(noteId, html: "<p>Fake edit</p>")
            h.fake.clearLog()

            let result = try await h.runDrain()

            #expect(result.blocked == 1, "\(damage)")
            #expect(h.fake.restRequests.map(\.method) == ["GET"], "\(damage)")
            #expect(try h.store.queueEntries().first?.lastError?.contains("plaintext") == true, "\(damage)")
        }
    }

    /// conflicts: "does not write at all when the pre-write read fails".
    @Test func doesNotWriteAtAllWhenThePreWriteReadFails() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()
        h.fake.script(.pgError(500, code: "57014", message: "upstream timeout")) { $0.method == "GET" }

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        #expect(h.fake.restRequests.map(\.method) == ["GET"])
        #expect(try h.local(noteId).syncStatus == "pending")
    }

    // MARK: Zero-row updates

    /// conflicts: "retries without a reinsert when the version is unchanged but nothing
    /// matched". Row-level security hid the row: retry, never insert.
    @Test func retriesWithoutAReinsertWhenTheVersionIsUnchanged() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()
        h.fake.updatesMatchNothing = true

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        #expect(h.fake.lines([noteId: "<note>"]).map { String($0.prefix(5)) } == ["GET n", "PATCH", "GET n"])
        #expect(!h.fake.restRequests.contains { $0.method == "POST" })
        let entry = try #require(try h.store.queueEntries().first)
        #expect(entry.retryCount == 1)
        #expect(entry.status == "pending")
        #expect(try h.local(noteId).syncStatus == "pending")
    }

    /// conflicts: "marks the conflict rather than retrying when no conflict handler is
    /// registered". The content changed between the read and the write.
    @Test func marksTheConflictWhenTheContentChangedDuringTheWrite() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()
        let fake = h.fake
        let fired = Flag()
        fake.beforeHandling = { request in
            if request.method == "PATCH", fired.setOnce() { fake.otherDeviceEdits(noteId) }
        }
        let localBefore = try h.local(noteId)

        let result = try await h.runDrain()

        #expect(result.conflicts == 1)
        #expect(h.fake.restRequests.map(\.method) == ["GET", "PATCH", "GET"])
        #expect(h.fake.note(noteId)?.contentHash == "other-device-hash")
        #expect(try h.local(noteId).encryptedPayload == localBefore.encryptedPayload)
        #expect(try h.local(noteId).syncStatus == "conflict")
        #expect(try h.store.noteConflict(noteId: noteId)?.serverContentHash == "other-device-hash")
    }

    /// conflicts: "does not raise a conflict when the other device changed only
    /// metadata, and keeps its change". It merges once and writes again.
    @Test func mergesMetadataOnceAndWritesAgain() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()
        let fake = h.fake
        let fired = Flag()
        fake.beforeHandling = { request in
            if request.method == "PATCH", fired.setOnce() { fake.otherDevicePins(noteId) }
        }

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(result.conflicts == 0)
        let patches = h.fake.restRequests.filter { $0.method == "PATCH" }
        #expect(h.fake.restRequests.map(\.method) == ["GET", "PATCH", "GET", "PATCH"])
        #expect(patches[1].value("updated_at") != patches[0].value("updated_at"))
        #expect(patches[1].bodyObject?["pinned"] == nil)
        let server = try #require(h.fake.note(noteId))
        #expect(server.pinned)
        #expect(server.contentHash == (try h.local(noteId)).contentHash)
        #expect(try h.local(noteId).pinned)
        #expect(try h.local(noteId).syncStatus == "synced")
    }

    /// conflicts: "writes again over the newer version when it holds the same content".
    @Test func writesAgainOverTheNewerVersionWhenItHoldsTheSameContent() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        let local = try h.local(noteId)
        h.fake.clearLog()
        let fake = h.fake
        let fired = Flag()
        fake.beforeHandling = { request in
            if request.method == "PATCH", fired.setOnce() {
                fake.otherDeviceEdits(noteId, hash: local.contentHash, payload: local.encryptedPayload)
            }
        }

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(result.conflicts == 0)
        #expect(h.fake.restRequests.map(\.method) == ["GET", "PATCH", "GET", "PATCH"])
        #expect(try h.local(noteId).syncStatus == "synced")
    }

    /// conflicts: "leaves local metadata alone when a newer local write for the note is
    /// queued".
    @Test func leavesLocalMetadataAloneWhenANewerLocalWriteIsQueued() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        try h.store.enqueue(.softDelete, entityType: .note, entityId: noteId, payload: #"{"deletedAt":"2026-12-14T00:00:00.000Z"}"#, at: h.clock)
        let fake = h.fake
        let fired = Flag()
        fake.beforeHandling = { request in
            if request.method == "PATCH", fired.setOnce() { fake.otherDevicePins(noteId) }
        }
        // One entry at a time: only the update.
        let update = try #require(try h.store.pendingQueue().first { $0.operation == "update" })
        let outcome = await (try h.transport()).send(update)

        #expect(outcome == .processed)
        #expect(h.fake.note(noteId)?.pinned == true)
        #expect(try h.local(noteId).pinned == false)
    }

    /// iOS: the metadata merge happens once. A row that keeps changing retries; it
    /// cannot loop.
    @Test func aRowThatKeepsChangingRetriesAndCannotLoop() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()
        let fake = h.fake
        fake.beforeHandling = { request in
            if request.method == "PATCH" { fake.otherDevicePins(noteId) }
        }

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        #expect(h.fake.restRequests.map(\.method) == ["GET", "PATCH", "GET", "PATCH", "GET"])
        #expect(try h.store.queueEntries().first?.lastError?.contains("kept changing") == true)
    }

    /// conflicts: "fails closed rather than comparing null hashes on the newer row".
    @Test func failsClosedRatherThanComparingNullHashesOnTheNewerRow() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        h.fake.clearLog()
        let fake = h.fake
        let fired = Flag()
        fake.beforeHandling = { request in
            guard request.method == "PATCH", fired.setOnce(), var row = fake.note(noteId) else { return }
            row.contentHash = ""
            row.updatedAt = fake.nextStamp()
            fake.put(row)
        }

        let result = try await h.runDrain()

        #expect(result.blocked == 1)
        #expect(h.fake.restRequests.map(\.method) == ["GET", "PATCH", "GET"])
    }

    /// queue: "still rebuilds a row that is genuinely missing after a filtered write";
    /// conflicts: "rebuilds the row from the local record when an update finds nothing
    /// to update".
    @Test func stillRebuildsARowThatIsGenuinelyMissingAfterAFilteredWrite() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit</p>")
        let before = try #require(h.fake.note(noteId)).updatedAt
        h.fake.clearLog()
        let fake = h.fake
        let fired = Flag()
        fake.beforeHandling = { request in
            if request.method == "PATCH", fired.setOnce() { fake.otherDeviceDeletes(noteId) }
        }

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([noteId: "<note>"]) == [
            "GET notes?select=*&id=eq.<note>",
            "PATCH notes?id=eq.<note>&updated_at=eq.\(SupabaseNoteWriteServer.formEncode(before))&select=* Prefer:return=representation Accept:object {content,content_hash,encrypted_payload,encryption_iv,encryption_version,title}",
            "GET notes?select=*&id=eq.<note>",
            "GET notes?select=updated_at&id=eq.<note>",
            "POST notes?select=updated_at Prefer:return=representation Accept:object {content,content_hash,created_at,deleted_at,display_updated_at,encrypted_payload,encryption_iv,encryption_version,id,pinned,title}",
        ])
        let local = try h.local(noteId)
        let server = try #require(h.fake.note(noteId))
        #expect(server.encryptedPayload == local.encryptedPayload)
        #expect(server.contentHash == local.contentHash)
        #expect(server.createdAt == ServerTimestamp.isoString(milliseconds: local.createdAt))
        #expect(local.syncStatus == "synced")
        #expect(local.serverUpdatedAtRaw == server.updatedAt)
        #expect(h.fake.violations.isEmpty)
    }

    // MARK: Rebuild

    /// conflicts: "re-queues tag links when it rebuilds a note" and "retires the dead
    /// create entry once a rebuild satisfies it". A second rebuild adds no duplicates.
    @Test func reQueuesTagLinksWhenItRebuildsANote() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let tagA = LowercaseUUID(UUID()), tagB = LowercaseUUID(UUID())
        try h.store.createTag(id: tagA, name: "Fake A", color: "gold", at: h.clock)
        try h.store.createTag(id: tagB, name: "Fake B", color: "sage", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tagA, at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tagB, at: h.clock)
        try await h.runDrain()
        #expect(h.fake.noteTags.count == 2)
        #expect(try h.store.queueEntries().isEmpty)

        for round in 1...2 {
            // A dead create for the note, blocked, as an earlier failure left it.
            try h.writeDirectly { db in
                try LocalNoteDatabase.insertQueueEntry(db, operation: "create", entityType: "note", entityId: noteId, payload: LocalNoteDatabase.notePayload(EncryptedNote(ciphertext: "ZmFrZQ==", iv: "ZmFrZQ==", contentHash: "ZmFrZQ==", version: 1), includePinned: true), at: 1)
                try db.execute(sql: "UPDATE syncQueue SET status = 'blocked', blockedAt = 1 WHERE operation = 'create'")
            }
            h.fake.otherDeviceDeletes(noteId)
            #expect(h.fake.noteTags.isEmpty)
            try h.edit(noteId, html: "<p>Fake edit \(round)</p>")

            let result = try await h.runDrain()

            #expect(result.processed == 1, "round \(round)")
            let queued = try h.store.queueEntries()
            #expect(queued.map(\.operation).sorted() == ["add_tag", "add_tag"], "round \(round)")
            #expect(Set(queued.map(\.entityId)) == ["\(noteId):\(tagA.value)", "\(noteId):\(tagB.value)"], "round \(round)")
            #expect(try h.store.noteTagLinks().allSatisfy { $0.syncStatus == "pending" && $0.lastSyncedAt == nil })

            let second = try await h.runDrain()
            #expect(second.processed == 2, "round \(round)")
            #expect(h.fake.noteTags.count == 2, "round \(round)")
            #expect(try h.store.queueEntries().isEmpty, "round \(round)")
        }
    }

    /// iOS: a second rebuild before the first's links are sent queues each link once.
    @Test func aSecondRebuildDoesNotDuplicateLinks() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tag, at: h.clock)
        try await h.runDrain()

        try h.store.settleRebuiltNote(noteId: noteId, at: h.clock)
        try h.store.settleRebuiltNote(noteId: noteId, at: h.clock)

        #expect(try h.store.queueEntries().map(\.entityId) == ["\(noteId):\(tag.value)"])
    }

    /// conflicts: "re-creates the note instead of blocking when a pin targets a row the
    /// server lost".
    @Test func reCreatesTheNoteWhenAPinTargetsARowTheServerLost() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        h.fake.otherDeviceDeletes(noteId)
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([noteId: "<note>"]) == [
            "PATCH notes?id=eq.<note>&select=* Prefer:return=representation Accept:object {pinned}",
            "GET notes?select=updated_at&id=eq.<note>",
            "POST notes?select=updated_at Prefer:return=representation Accept:object {content,content_hash,created_at,deleted_at,display_updated_at,encrypted_payload,encryption_iv,encryption_version,id,pinned,title}",
        ])
        #expect(h.fake.note(noteId)?.pinned == true)
        #expect(h.fake.note(noteId)?.encryptedPayload == (try h.local(noteId)).encryptedPayload)
    }

    /// iOS (PR 345 review): a pin sent first must not hide another device's edit from
    /// the content update queued after it.
    @Test func aPinBeforeAnEditDoesNotHideAnotherDevicesWords() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        h.fake.otherDeviceEdits(noteId)
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)
        try h.edit(noteId, html: "<p>Fake edit after the pin</p>")

        let result = try await h.runDrain(concurrency: 1)

        #expect(result.conflicts == 1)
        #expect(h.fake.note(noteId)?.contentHash == "other-device-hash")
        #expect(h.fake.note(noteId)?.pinned == true)
        #expect(try h.local(noteId).syncStatus == "conflict")
    }

    /// Should not fire: this device's own pin, then its own edit, is no conflict.
    @Test func ownPinThenOwnEditIsNoConflict() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit after the pin</p>")

        let result = try await h.runDrain()

        #expect(result.conflicts == 0)
        let local = try h.local(noteId)
        #expect(local.syncStatus == "synced")
        #expect(h.fake.note(noteId)?.contentHash == local.contentHash)
        #expect(h.fake.note(noteId)?.pinned == true)
    }

    /// conflicts: "does not rebuild a row that is still on the server".
    @Test func doesNotRebuildARowThatIsStillOnTheServer() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)
        h.fake.clearLog()
        h.fake.hideNextReturnedRows = 1

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        #expect(h.fake.restRequests.map(\.method) == ["PATCH", "GET"])
        #expect(h.fake.notes.count == 1)
    }

    /// conflicts: "retries rather than blocking when a rebuilt note is not yet
    /// confirmed", and "names the failure when a rebuilt note never lands".
    @Test func namesTheFailureWhenARebuiltNoteNeverLands() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        h.fake.otherDeviceDeletes(noteId)
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)
        h.fake.script(.zeroRows) { $0.method == "POST" && $0.table == "notes" }

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        let entry = try #require(try h.store.queueEntries().first)
        #expect(entry.lastError?.contains("did not appear on the server") == true)
        #expect(entry.status == "pending")
    }

    /// iOS: a rebuild whose returned row is filtered is confirmed by a read, then
    /// settled.
    @Test func aRebuildWhoseReturnedRowIsFilteredIsConfirmed() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        h.fake.otherDeviceDeletes(noteId)
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)
        h.fake.hideNextReturnedRows = 1
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.restRequests.map(\.method) == ["PATCH", "GET", "POST", "GET"])
        #expect(try h.local(noteId).serverUpdatedAtRaw == h.fake.note(noteId)?.updatedAt)
    }

    /// conflicts: "drops a pin whose note no longer exists on this device".
    @Test func dropsAPinWhoseNoteNoLongerExistsOnThisDevice() async throws {
        let h = try await WriteHarness.make()
        let noteId = LowercaseUUID(UUID()).value
        try SyncKit.pin(h.store, noteId: noteId, at: h.clock)

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.restRequests.map(\.method) == ["PATCH", "GET"])
        #expect(h.fake.notes.isEmpty)
    }

    // MARK: Soft delete, restore, delete

    @Test func softDeleteAndRestoreWriteOnlyTheirColumn() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        let seenBefore = try h.local(noteId).serverUpdatedAtRaw
        try h.store.enqueue(.softDelete, entityType: .note, entityId: noteId, payload: #"{"deletedAt":"2026-12-14T00:00:00.000Z"}"#, at: h.clock)
        h.fake.clearLog()
        _ = try await h.runDrain()
        #expect(h.fake.note(noteId)?.deletedAt == "2026-12-14T00:00:00.000Z")

        try h.store.enqueue(.restore, entityType: .note, entityId: noteId, payload: "{}", at: h.clock)
        _ = try await h.runDrain()

        #expect(h.fake.lines([noteId: "<note>"]) == [
            "PATCH notes?id=eq.<note>&select=updated_at Prefer:return=representation Accept:object {deleted_at}",
            "PATCH notes?id=eq.<note>&select=* Prefer:return=representation Accept:object {deleted_at}",
        ])
        #expect(h.fake.note(noteId)?.deletedAt == nil)
        // A metadata reply has no content hash: the version last seen stays as it was.
        #expect(try h.local(noteId).serverUpdatedAtRaw == seenBefore)
        #expect(try h.local(noteId).syncStatus == "synced")
        #expect(h.fake.violations.isEmpty)
    }

    /// queue: "does not suppress a delete error whose message says 0 rows". A delete of
    /// a row already gone is done, not blocked.
    @Test func aDeleteOfARowAlreadyGoneIsDone() async throws {
        let h = try await WriteHarness.make()
        let noteId = LowercaseUUID(UUID()).value
        try h.store.enqueue(.delete, entityType: .note, entityId: noteId, payload: "{}", at: h.clock)

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([noteId: "<note>"]) == ["DELETE notes?id=eq.<note>"])

        let other = LowercaseUUID(UUID()).value
        try h.store.enqueue(.delete, entityType: .note, entityId: other, payload: "{}", at: h.clock)
        h.fake.script(.pgError(400, code: "22023", message: "0 rows")) { $0.method == "DELETE" }
        let refused = try await h.runDrain()
        #expect(refused.blocked == 1)
    }

    @Test func aDeleteRemovesTheRowAndItsLinks() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tag, at: h.clock)
        try await h.runDrain()
        try h.store.enqueue(.delete, entityType: .note, entityId: noteId, payload: "{}", at: h.clock)

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.notes.isEmpty)
        #expect(h.fake.noteTags.isEmpty)
    }
}

@Suite("Sync writes: tags and links")
struct SyncWriteTagTests {
    /// queue: "should process a create-tag entry successfully".
    @Test func processesACreateTagEntrySuccessfully() async throws {
        let h = try await WriteHarness.make()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "forest", at: h.clock)

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([tag.value: "<tag>"]) == [
            "GET tags?select=id%2Ccreated_at%2Cupdated_at&id=eq.<tag>",
            "POST tags?select=* Prefer:return=representation Accept:object {color,id,name}",
        ])
        #expect(h.fake.tags.first?.name == "Fake")
        #expect(try h.store.tag(id: tag.value)?.syncStatus == "synced")
        #expect(h.fake.violations.isEmpty)
    }

    /// iOS: the web blocks on a tag name clash (`UNIQUE(user_id, name)`). iOS adopts the
    /// server's tag and re-points the local links to it.
    @Test func repairsATagNameClash() async throws {
        let h = try await WriteHarness.make()
        let noteA = try h.createNote(), noteB = try h.createNote()
        try await h.runDrain()
        let serverTag = LowercaseUUID(UUID())
        h.fake.putTag(.init(userId: Kit.testUser.value, id: serverTag.value, name: "Work", color: "plum", createdAt: "2026-12-01T00:00:00+00:00", updatedAt: "2026-12-02T00:00:00.123456+00:00"))
        let localTag = LowercaseUUID(UUID())
        try h.store.createTag(id: localTag, name: "Work", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteA)!, tagId: localTag, at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteB)!, tagId: localTag, at: h.clock)
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.blocked == 0)
        #expect(h.fake.lines([localTag.value: "<local>"]) == [
            "GET tags?select=id%2Ccreated_at%2Cupdated_at&id=eq.<local>",
            "POST tags?select=* Prefer:return=representation Accept:object {color,id,name}",
            "GET tags?select=*&name=eq.Work",
            // This device does not know the holder, so it reads it again before adopting
            // it: a delete of its own may have landed meanwhile (172-1).
            "GET tags?select=*&name=eq.Work",
        ])
        #expect(try h.store.tag(id: localTag.value) == nil)
        #expect(try h.store.tag(id: serverTag.value)?.syncStatus == "synced")
        #expect(try h.store.noteTagLinks().map(\.tagId) == [serverTag.value, serverTag.value])
        #expect(Set(try h.store.queueEntries().map(\.entityId)) == ["\(noteA):\(serverTag.value)", "\(noteB):\(serverTag.value)"])

        let second = try await h.runDrain()
        #expect(second.processed == 2)
        #expect(h.fake.noteTags == [
            .init(userId: Kit.testUser.value, noteId: noteA, tagId: serverTag.value),
            .init(userId: Kit.testUser.value, noteId: noteB, tagId: serverTag.value),
        ])
        #expect(h.fake.tags.count == 1)
        #expect(h.fake.violations.isEmpty)
    }

    /// iOS: the repair never deletes a tag that still has links it did not re-point.
    @Test func theTagRepairNeverDeletesATagThatStillHasLinks() async throws {
        let h = try await WriteHarness.make()
        let noteA = try h.createNote(), noteB = try h.createNote()
        try await h.runDrain()
        h.fake.putTag(.init(userId: Kit.testUser.value, id: LowercaseUUID(UUID()).value, name: "Work", color: "plum", createdAt: "2026-12-01T00:00:00+00:00", updatedAt: "2026-12-01T00:00:00+00:00"))
        let localTag = LowercaseUUID(UUID())
        try h.store.createTag(id: localTag, name: "Work", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteA)!, tagId: localTag, at: h.clock)
        let queueBefore = try h.store.queueEntries().map(\.clientMutationId)
        h.store.beforeDeletingRepairedTag = { db in
            try db.execute(sql: "INSERT INTO noteTags (noteId, tagId, syncStatus) VALUES (?, ?, 'pending')", arguments: [noteB, localTag.value])
        }

        let result = try await h.runDrain()

        #expect(result.blocked == 1)
        #expect(try h.store.tag(id: localTag.value) != nil)
        #expect(try h.store.noteTagLinks().map(\.tagId) == [localTag.value])
        #expect(try h.store.queueEntries().map(\.clientMutationId).sorted() == queueBefore.sorted())
    }

    /// queue: the web ignores a duplicate link (23505). iOS: a 23505 on a note-tag
    /// insert never runs the tag repair.
    @Test func a23505OnANoteTagInsertIsDoneAndNeverRunsTheTagRepair() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try await h.runDrain()
        h.fake.putLink(.init(userId: Kit.testUser.value, noteId: noteId, tagId: tag.value))
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tag, at: h.clock)
        h.fake.clearLog()

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(h.fake.lines([noteId: "<note>", tag.value: "<tag>"]) == ["POST note_tags {note_id,tag_id}"])
        #expect(try h.store.queueEntries().isEmpty)
    }

    // MARK: The link row after a send

    /// A synced note, and a tag on the server and here.
    private func noteAndTag(_ h: WriteHarness, tagName: String = "Fake") async throws -> (noteId: LowercaseUUID, tagId: LowercaseUUID) {
        let noteId = LowercaseUUID(try h.createNote())!
        let tagId = LowercaseUUID(UUID())
        try h.store.createTag(id: tagId, name: tagName, color: "gold", at: h.clock)
        try await h.runDrain()
        return (noteId, tagId)
    }

    @Test func aSentLinkIsSyncedHere() async throws {
        let h = try await WriteHarness.make()
        let (noteId, tagId) = try await noteAndTag(h)
        #expect(try h.store.addTag(tagId: tagId, toNote: noteId, at: h.clock))
        #expect(try h.store.noteTagLinks().map(\.syncStatus) == ["pending"])

        try await h.runDrain()

        let link = try #require(try h.store.noteTagLinks().first)
        #expect(link.syncStatus == "synced")
        #expect(link.lastSyncedAt == LocalNoteDatabase.milliseconds(h.clock))
    }

    /// The server already has the link (`23505`): it is synced too.
    @Test func aLinkTheServerAlreadyHasIsSyncedHere() async throws {
        let h = try await WriteHarness.make()
        let (noteId, tagId) = try await noteAndTag(h)
        h.serverLink(noteId.value, tagId.value)
        #expect(try h.store.addTag(tagId: tagId, toNote: noteId, at: h.clock))

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        let link = try #require(try h.store.noteTagLinks().first)
        #expect(link.syncStatus == "synced")
        #expect(link.lastSyncedAt == LocalNoteDatabase.milliseconds(h.clock))
    }

    /// Untagged and tagged again while the first add is out: the newer add is still
    /// queued, so the link waits for it.
    @Test func aLinkWithANewerAddQueuedStaysPendingUntilThatOneIsSent() async throws {
        let h = try await WriteHarness.make()
        let (noteId, tagId) = try await noteAndTag(h)
        #expect(try h.store.addTag(tagId: tagId, toNote: noteId, at: h.clock))
        let held = h.fake.hold { $0.method == "POST" && $0.table == "note_tags" }
        let running = Task { try await h.runDrain() }
        await held.untilArrived()
        #expect(try h.store.removeTag(tagId: tagId, fromNote: noteId, at: h.clock))
        #expect(try h.store.addTag(tagId: tagId, toNote: noteId, at: h.clock))
        held.open()
        _ = try await running.value

        #expect(try h.store.queueEntries().map(\.operation) == ["add_tag"])
        let waiting = try #require(try h.store.noteTagLinks().first)
        #expect(waiting.syncStatus == "pending")
        #expect(waiting.lastSyncedAt == nil)

        try await h.runDrain()
        #expect(try h.store.queueEntries().isEmpty)
        #expect(try h.store.noteTagLinks().map(\.syncStatus) == ["synced"])
    }

    /// Untagged while the add is out: the link is not put back.
    @Test func aLinkRemovedWhileItsAddIsOutIsNotPutBack() async throws {
        let h = try await WriteHarness.make()
        let (noteId, tagId) = try await noteAndTag(h)
        #expect(try h.store.addTag(tagId: tagId, toNote: noteId, at: h.clock))
        let held = h.fake.hold { $0.method == "POST" && $0.table == "note_tags" }
        let running = Task { try await h.runDrain() }
        await held.untilArrived()
        #expect(try h.store.removeTag(tagId: tagId, fromNote: noteId, at: h.clock))
        held.open()
        _ = try await running.value

        #expect(try h.store.noteTagLinks().isEmpty)
        #expect(try h.store.queueEntries().map(\.operation) == ["remove_tag"])
        try await h.runDrain()
        #expect(h.fake.noteTags.isEmpty)
        #expect(try h.store.noteTagLinks().isEmpty)
    }

    /// One link sent, one that will retry, one that blocked: only the first is synced.
    @Test func aLinkWhoseSendFailedStaysPending() async throws {
        let h = try await WriteHarness.make()
        let (noteId, sent) = try await noteAndTag(h, tagName: "Fake sent")
        let retried = LowercaseUUID(UUID()), blocked = LowercaseUUID(UUID())
        try h.store.createTag(id: retried, name: "Fake retried", color: "gold", at: h.clock)
        try h.store.createTag(id: blocked, name: "Fake blocked", color: "gold", at: h.clock)
        try await h.runDrain()
        for tagId in [sent, retried, blocked] {
            #expect(try h.store.addTag(tagId: tagId, toNote: noteId, at: h.clock))
        }
        h.fake.script(.pgError(503, code: "XX000", message: "Fake unavailable")) {
            $0.method == "POST" && $0.table == "note_tags" && $0.bodyObject?["tag_id"] as? String == retried.value
        }
        h.fake.script(.pgError(403, code: "42501", message: "Fake refusal")) {
            $0.method == "POST" && $0.table == "note_tags" && $0.bodyObject?["tag_id"] as? String == blocked.value
        }

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(result.failed == 1)
        #expect(result.blocked == 1)
        for link in try h.store.noteTagLinks() {
            #expect(link.syncStatus == (link.tagId == sent.value ? "synced" : "pending"))
            #expect((link.lastSyncedAt == nil) == (link.tagId != sent.value))
        }
    }

    /// Only an add says the server has the link.
    @Test func aSentRemoveNeverMarksALinkSynced() async throws {
        let h = try await WriteHarness.make()
        let (noteId, tagId) = try await noteAndTag(h)
        try h.seedLink(noteId.value, tagId.value, status: "pending")
        try h.store.enqueue(.removeTag, entityType: .noteTag, entityId: "\(noteId.value):\(tagId.value)", payload: #"{"noteId":"\#(noteId.value)","tagId":"\#(tagId.value)"}"#, at: h.clock)

        let result = try await h.runDrain()

        #expect(result.processed == 1)
        #expect(try h.store.noteTagLinks().map(\.syncStatus) == ["pending"])
    }

    /// conflicts: "leaves a note-tag insert pending when its parent row has not synced
    /// yet".
    @Test func leavesANoteTagInsertPendingWhenItsParentHasNotSynced() async throws {
        let h = try await WriteHarness.make()
        let noteId = LowercaseUUID(UUID()).value
        let tag = LowercaseUUID(UUID()).value
        try SyncKit.addTag(h.store, noteId: noteId, tagId: tag, at: h.clock)

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        let entry = try #require(try h.store.queueEntries().first)
        #expect(entry.status == "pending")
        #expect(entry.lastError?.hasPrefix("[23503]") == true)
    }

    @Test func removeTagDeletesOnlyThatLink() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(noteId)!, tagId: tag, at: h.clock)
        try await h.runDrain()
        try h.store.enqueue(.removeTag, entityType: .noteTag, entityId: "\(noteId):\(tag.value)", payload: #"{"noteId":"\#(noteId)","tagId":"\#(tag.value)"}"#, at: h.clock)
        h.fake.clearLog()

        _ = try await h.runDrain()

        #expect(h.fake.lines([noteId: "<note>", tag.value: "<tag>"]) == ["DELETE note_tags?note_id=eq.<note>&tag_id=eq.<tag>"])
        #expect(h.fake.noteTags.isEmpty)
    }

    @Test func tagUpdateAndDelete() async throws {
        let h = try await WriteHarness.make()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try await h.runDrain()
        try h.store.enqueue(.update, entityType: .tag, entityId: tag.value, payload: #"{"name":"Renamed","color":"sage"}"#, at: h.clock)
        try h.store.enqueue(.delete, entityType: .tag, entityId: tag.value, payload: "{}", at: h.clock.addingTimeInterval(1))
        h.fake.clearLog()

        // The delete compacts the update away (`queueSyncOperation`).
        _ = try await h.runDrain()

        #expect(h.fake.lines([tag.value: "<tag>"]) == ["DELETE tags?id=eq.<tag>"])
        #expect(h.fake.tags.isEmpty)

        let renamed = LowercaseUUID(UUID())
        try h.store.createTag(id: renamed, name: "Fake two", color: "gold", at: h.clock)
        try await h.runDrain()
        try h.store.enqueue(.update, entityType: .tag, entityId: renamed.value, payload: #"{"name":"Renamed","color":"sage"}"#, at: h.clock)
        h.fake.clearLog()
        _ = try await h.runDrain()
        #expect(h.fake.lines([renamed.value: "<tag>"]) == ["PATCH tags?id=eq.<tag>&select=* Prefer:return=representation Accept:object {color,name}"])
        #expect(h.fake.tags.first?.name == "Renamed")
    }

    /// iOS: a tag update that matches no row confirms the tag is gone before deleting
    /// the local copy. The web deletes on the zero rows alone.
    @Test func aTagUpdateMatchingNoRowConfirmsBeforeDeletingTheLocalTag() async throws {
        let h = try await WriteHarness.make()
        let tag = LowercaseUUID(UUID())
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try await h.runDrain()
        try h.store.enqueue(.update, entityType: .tag, entityId: tag.value, payload: #"{"name":"Renamed","color":"sage"}"#, at: h.clock)
        h.fake.hideNextReturnedRows = 1

        let result = try await h.runDrain()

        #expect(result.failed == 1)
        #expect(try h.store.tag(id: tag.value) != nil)
    }

    /// iOS (PR 345 Claude review): a rename of a tag another device deleted removes
    /// the local tag with its links and queued links, so no link is left to retry
    /// against a missing tag until it is stale-blocked.
    @Test func aRenameOfATagDeletedElsewhereDropsItsLinksToo() async throws {
        let h = try await WriteHarness.make()
        let tag = LowercaseUUID(UUID())
        let linked = try h.createNote()
        let queuedOnly = try h.createNote()
        try h.store.createTag(id: tag, name: "Fake", color: "gold", at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(linked)!, tagId: tag, at: h.clock)
        try await h.runDrain()
        h.fake.otherDeviceDeletesTag(tag.value)
        try h.store.enqueue(.update, entityType: .tag, entityId: tag.value, payload: #"{"name":"Renamed","color":"sage"}"#, at: h.clock)
        try h.store.addTagToNote(noteId: LowercaseUUID(queuedOnly)!, tagId: tag, at: h.clock)

        let result = try await h.runDrain(concurrency: 1)

        #expect(result.failed == 0)
        #expect(try h.store.tag(id: tag.value) == nil)
        #expect(try h.store.noteTagLinks().filter { $0.tagId == tag.value }.isEmpty)
        #expect(try h.store.queueEntries().isEmpty)
        #expect(h.fake.tags.isEmpty)
    }
}

/// A flag set once, safe to read from any thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    /// True the first time only.
    func setOnce() -> Bool {
        lock.withLock {
            defer { set = true }
            return !set
        }
    }
}
