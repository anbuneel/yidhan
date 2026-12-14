import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore

@Suite("Sync queue: enqueue, compaction, order")
struct SyncQueueTests {
    // Web: 'should return entries in dependency order (creates first)'
    // (src/services/offlineNotes.test.ts, getPendingSyncQueue)
    @Test func shouldReturnEntriesInDependencyOrderCreatesFirst() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let early = SyncKit.now.addingTimeInterval(-60)
        let noteA = try SyncKit.createNote(in: store, at: early)
        let link = try SyncKit.addTag(store, noteId: noteA, tagId: SyncKit.id(), at: early)
        let pin = try SyncKit.pin(store, noteId: noteA, at: early.addingTimeInterval(1))
        let tag = try SyncKit.tagCreate(store, at: SyncKit.now)
        let noteB = try SyncKit.createNote(in: store, at: SyncKit.now)

        let order = try store.pendingQueue().map { "\($0.entityType)/\($0.operation)/\($0.entityId)" }
        #expect(order == [
            "note/create/\(noteA)", "tag/create/\(tag)", "note/create/\(noteB)",
            "note/pin/\(noteA)",
            "noteTag/add_tag/\(try SyncKit.entry(store, link)!.entityId)",
        ])
        _ = pin
    }

    // Web: 'should exclude blocked entries from automatic processing'
    @Test func shouldExcludeBlockedEntriesFromAutomaticProcessing() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let pending = try SyncKit.tagCreate(store)
        let blocked = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, blocked, retryCount: 5, status: "blocked")
        #expect(try store.pendingQueue().map(\.entityId) == [pending])
        // Web: 'should return count of pending operations only'
        #expect(try store.queueCounts() == (1, 1))
    }

    // Web: 'should reset blocked entries back to pending' (retryBlockedSyncEntries)
    @Test func shouldResetBlockedEntriesBackToPending() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, id, retryCount: 5, lastAttemptAt: SyncKit.now, status: "blocked")
        #expect(try store.retryBlockedEntries(at: SyncKit.now) == 1)
        let reset = try #require(try SyncKit.entry(store, id))
        #expect(reset.status == "pending")
        #expect(reset.retryCount == 0)
        #expect(reset.lastError == nil)
        #expect(reset.blockedAt == nil)
        #expect(reset.lastAttemptAt == nil)
        #expect(try store.queueCounts() == (1, 0))
    }

    // Web: 'should compact previous update entries in sync queue' (offlineTags.test.ts),
    // and compactQueueForEntity's other rules.
    @Test func compactsAsTheWebDoes() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let tag = try SyncKit.tagCreate(store)
        try store.enqueue(.update, entityType: .tag, entityId: tag, payload: #"{"name":"A"}"#, at: SyncKit.now)
        try store.enqueue(.update, entityType: .tag, entityId: tag, payload: #"{"name":"B"}"#, at: SyncKit.now)
        #expect(try store.queueEntries().map(\.operation) == ["create", "update"])
        #expect(try store.queueEntries().last?.payload == #"{"name":"B"}"#)

        // A delete clears every earlier pending entry for the entity but its create.
        try store.enqueue(.delete, entityType: .tag, entityId: tag, payload: "{}", at: SyncKit.now)
        #expect(try store.queueEntries().map(\.operation) == ["create", "delete"])

        // Pins compact pins; soft_delete and restore compact each other.
        let note = try SyncKit.createNote(in: store)
        try SyncKit.pin(store, noteId: note)
        try SyncKit.pin(store, noteId: note)
        try store.enqueue(.softDelete, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
        try store.enqueue(.restore, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
        #expect(try store.queueEntries().filter { $0.entityId == note }.map(\.operation) == ["create", "pin", "restore"])

        // A link's add and remove compact each other.
        let linkTag = SyncKit.id()
        try SyncKit.addTag(store, noteId: note, tagId: linkTag)
        try store.enqueue(.removeTag, entityType: .noteTag, entityId: "\(note):\(linkTag)", payload: "{}", at: SyncKit.now)
        #expect(try store.queueEntries().filter { $0.entityType == "noteTag" }.map(\.operation) == ["remove_tag"])
    }

    /// Not the web, which keeps blocked entries: a newer write replaces the blocked
    /// entries it supersedes, so "Retry blocked changes" cannot send a state the reader
    /// has since replaced. Entries outside the new write's set stay.
    @Test func aNewerWriteReplacesTheBlockedEntriesItSupersedes() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = SyncKit.id()
        let blockedPin = try SyncKit.pin(store, noteId: note)
        try SyncKit.setEntry(store, blockedPin, status: "blocked")
        let blockedTrash = try store.enqueue(.softDelete, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
        try SyncKit.setEntry(store, blockedTrash, status: "blocked")

        // A newer pin replaces the blocked pin and leaves the blocked trash.
        try SyncKit.pin(store, noteId: note)
        #expect(try SyncKit.entry(store, blockedPin) == nil)
        #expect(try store.queueEntries().map { "\($0.operation) \($0.status)" } == ["soft_delete blocked", "pin pending"])
        // A restore replaces the blocked trash.
        try store.enqueue(.restore, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
        #expect(try store.queueEntries().map { "\($0.operation) \($0.status)" } == ["pin pending", "restore pending"])

        // A blocked create is never superseded, not even by a delete.
        let tag = try SyncKit.tagCreate(store)
        let create = try #require(try store.queueEntries().first { $0.entityId == tag })
        try SyncKit.setEntry(store, create.clientMutationId, status: "blocked")
        try store.enqueue(.update, entityType: .tag, entityId: tag, payload: #"{"name":"A"}"#, at: SyncKit.now)
        try store.enqueue(.delete, entityType: .tag, entityId: tag, payload: "{}", at: SyncKit.now)
        #expect(try store.queueEntries().filter { $0.entityId == tag }.map { "\($0.operation) \($0.status)" } == ["create blocked", "delete pending"])
    }

    @Test func theQueueSurvivesClosingAndReopeningTheStore() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var store: LocalNoteDatabase? = try Kit.open(directory)
        let tag = try SyncKit.tagCreate(store!)
        let before = try store!.queueEntries()
        store = nil
        let reopened = try Kit.open(directory)
        #expect(try reopened.queueEntries() == before)
        #expect(try reopened.pendingQueue().map(\.entityId) == [tag])
    }

    @Test func enqueueRefusesWhatDoesNotFit() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = SyncKit.id()
        // Note creates and updates go through `apply`, with their row.
        for op in [QueueOperation.create, .update] {
            #expect(throws: LocalNoteDatabase.Failure.notQueueable) {
                try store.enqueue(op, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
            }
        }
        let refused: [(QueueOperation, QueueEntityType, String, String)] = [
            (.addTag, .note, note, "{}"),
            (.pin, .tag, note, "{}"),
            (.create, .noteTag, "\(note):\(SyncKit.id())", "{}"),
            (.addTag, .noteTag, note, "{}"),
            (.addTag, .noteTag, "\(note):\(SyncKit.id().uppercased())", "{}"),
            (.pin, .note, note.uppercased(), "{}"),
            (.pin, .note, note, "[1]"),
            (.pin, .note, note, "not json"),
        ]
        for (op, type, id, payload) in refused {
            #expect(throws: LocalNoteDatabase.Failure.invalidEntry) {
                try store.enqueue(op, entityType: type, entityId: id, payload: payload, at: SyncKit.now)
            }
        }
        #expect(try store.counts() == (0, 0))
    }
}

@Suite("Sync queue: stale entries")
struct StaleEntryTests {
    // Web: 'should block stale non-create entries older than 24 hours'
    @Test func shouldBlockStaleNonCreateEntriesOlderThan24Hours() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, id, retryCount: 3, createdAt: SyncKit.now.addingTimeInterval(-48 * SyncKit.hour))
        #expect(try store.blockStaleEntries(at: SyncKit.now) == 1)
        let blocked = try #require(try SyncKit.entry(store, id))
        #expect(blocked.status == "blocked")
        #expect(blocked.retryCount == 3)
        #expect(blocked.lastError?.contains("manual retry") == true)
        #expect(blocked.blockedAt == LocalNoteDatabase.milliseconds(SyncKit.now))
    }

    // Web: 'should not block retrying entries before the 24-hour stale threshold'
    @Test func shouldNotBlockRetryingEntriesBeforeThe24HourStaleThreshold() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, id, retryCount: 4, createdAt: SyncKit.now.addingTimeInterval(-2 * SyncKit.hour))
        #expect(try store.blockStaleEntries(at: SyncKit.now) == 0)
        #expect(try SyncKit.entry(store, id)?.status == "pending")
    }

    // Web: 'should NOT clean up stale create entries (preserves user data)'. The web test
    // uses an entry two hours old, so its age alone keeps it. This one is 48 hours old
    // with 5 retries: only the create rule keeps it.
    @Test func shouldNotCleanUpStaleCreateEntries() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = try SyncKit.createNote(in: store)
        let tag = try SyncKit.tagCreate(store)
        for entityId in [note, tag] {
            let id = try SyncKit.mutationId(ofOnlyEntryFor: entityId, in: store)
            try SyncKit.setEntry(store, id, retryCount: 5, createdAt: SyncKit.now.addingTimeInterval(-48 * SyncKit.hour))
        }
        #expect(try store.blockStaleEntries(at: SyncKit.now) == 0)
        #expect(try store.queueEntries().map(\.status) == ["pending", "pending"])
    }

    @Test func anEntryUnder3RetriesOrExactly24HoursOldIsNotBlocked() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let fewRetries = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, fewRetries, retryCount: 2, createdAt: SyncKit.now.addingTimeInterval(-72 * SyncKit.hour))
        // The web's cutoff is strict: `createdAt` below now minus 24 hours.
        let onTheLine = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, onTheLine, retryCount: 4, createdAt: SyncKit.now.addingTimeInterval(-24 * SyncKit.hour))
        #expect(try store.blockStaleEntries(at: SyncKit.now) == 0)
        #expect(try store.queueEntries().allSatisfy { $0.status == "pending" })
    }

    @Test func aStaleBlockedEntryCanBeRetried() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, id, retryCount: 3, createdAt: SyncKit.now.addingTimeInterval(-48 * SyncKit.hour))
        try store.blockStaleEntries(at: SyncKit.now)
        #expect(try store.retryBlockedEntries(at: SyncKit.now) == 1)
        #expect(try SyncKit.entry(store, id)?.status == "pending")
        // With its retries reset, the stale rule leaves it alone until it fails again.
        #expect(try store.blockStaleEntries(at: SyncKit.now) == 0)
    }
}
