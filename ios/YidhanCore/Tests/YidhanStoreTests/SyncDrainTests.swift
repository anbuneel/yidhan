import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore

/// Lets a MainActor object cross into a fake transport's `@Sendable` closure. The
/// closure only touches it inside `MainActor.run`.
final class MainActorBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

struct ExpectedTestError: Error, CustomStringConvertible {
    let description: String
}

// Web reference: describe('processQueue behavior') in src/services/syncEngine.queue.test.ts.
@Suite("Sync drain: processQueue behaviour")
struct SyncDrainTests {
    // Web: 'should return zero counts for empty queue'
    @Test func shouldReturnZeroCountsForEmptyQueue() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let transport = FakeTransport()
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result == DrainResult())
        #expect(transport.sent.isEmpty)
    }

    // Web: 'should process a create-note entry successfully' and 'should process a
    // create-tag entry successfully'. The server writes are 168-2; here, a processed
    // entry leaves the queue and the note row is not touched.
    @Test func shouldProcessACreateEntrySuccessfully() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = try SyncKit.createNote(in: store)
        let tag = try SyncKit.tagCreate(store)
        let rowBefore = try store.note(id: LowercaseUUID(note)!)
        let transport = FakeTransport()
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == 2)
        #expect(transport.sent.count == 2)
        #expect(Set(transport.sent.map(\.entityId)) == [note, tag])
        #expect(try store.queueEntries().isEmpty)
        // Marking the row synced needs the server's answer: 168-2.
        #expect(try store.note(id: LowercaseUUID(note)!) == rowBefore)
    }

    // Web: 'should process independent entities in parallel batches'
    @Test func shouldProcessIndependentEntitiesInParallelBatches() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        try SyncKit.createNote(in: store)
        try SyncKit.tagCreate(store)
        let transport = FakeTransport()
        transport.holdUntilStarted = 2
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == 2)
        #expect(transport.maxInFlight == 2)
        #expect(transport.events.prefix(2).allSatisfy { $0.hasPrefix("start") })
    }

    // Web: 'should cap concurrency within a batch'
    @Test func shouldCapConcurrencyWithinABatch() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        for _ in 0..<(QueueBatches.concurrencyLimit + 2) { try SyncKit.tagCreate(store) }
        let transport = FakeTransport()
        // The first wave waits until all of it has started; the code must not start more.
        transport.holdUntilStarted = QueueBatches.concurrencyLimit
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == QueueBatches.concurrencyLimit + 2)
        #expect(transport.maxInFlight == QueueBatches.concurrencyLimit)
        #expect(transport.sent.count == QueueBatches.concurrencyLimit + 2)
    }

    // Web: 'should increment retry count on retryable network error'
    @Test func shouldIncrementRetryCountOnRetryableNetworkError() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        try SyncKit.createNote(in: store)
        let transport = FakeTransport { _, _ in
            .failed(.server(status: 503, code: nil, message: "busy"))
        }
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == 0)
        #expect(result.failed == 1)
        let entry = try #require(try store.queueEntries().first)
        #expect(entry.retryCount == 1)
        #expect(entry.status == "pending")
        #expect(entry.lastError?.contains("busy") == true)
        #expect(entry.lastAttemptAt == LocalNoteDatabase.milliseconds(SyncKit.now))
    }

    /// `DECISIONS.md`, 2026-12-25: no answer says nothing about the change, so it uses up
    /// no try. Four were used before; the fifth would block it for good.
    @Test(arguments: [URLError.Code.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .secureConnectionFailed])
    func aLostConnectionNeverUsesUpATryHoweverOftenItDrops(_ code: URLError.Code) async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, id, retryCount: 4)
        let transport = FakeTransport { _, _ in .failed(SyncFailure(urlError: code, message: "Failed to fetch")) }
        let drain = SyncKit.drain(store, transport)
        for _ in 0..<7 {
            let result = try await drain.drain()
            #expect(result.failed == 1 && result.blocked == 0)
        }
        let entry = try #require(try SyncKit.entry(store, id))
        #expect(entry.retryCount == 4)
        #expect(entry.status == "pending")
        #expect(entry.lastError == "Failed to fetch")
    }

    /// Not a lost connection: an answer that says "busy" is counted, and an address or a
    /// certificate that will never work blocks at once.
    @Test func whatIsNoLostConnectionStillCountsOrBlocks() async throws {
        for (failure, status, count) in [
            (SyncFailure.server(status: 503, code: nil, message: "busy"), "pending", 1),
            (SyncFailure.retryable("Fake: try again"), "pending", 1),
            (SyncFailure(urlError: .badURL, message: "bad"), "blocked", 1),
            (SyncFailure(urlError: .serverCertificateUntrusted, message: "bad"), "blocked", 1),
            (SyncFailure.server(status: nil, code: nil, message: "unknown"), "blocked", 1),
        ] {
            let directory = Kit.temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = try Kit.open(directory)
            let id = try SyncKit.pin(store, noteId: SyncKit.id())
            _ = try await SyncKit.drain(store, FakeTransport { _, _ in .failed(failure) }).drain()
            let entry = try #require(try SyncKit.entry(store, id))
            #expect(entry.status == status, "\(failure)")
            #expect(entry.retryCount == count, "\(failure)")
        }
    }

    // Web: 'should block entry after max retries (5)'
    @Test func shouldBlockEntryAfterMaxRetries5() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, id, retryCount: 4)
        let transport = FakeTransport { _, _ in .failed(.server(status: 503, code: nil, message: "service unavailable")) }
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.failed == 0)
        #expect(result.blocked == 1)
        #expect(result.errors.count == 1)
        let entry = try #require(try SyncKit.entry(store, id))
        #expect(entry.retryCount == 5)
        #expect(entry.status == "blocked")
        #expect(entry.lastError?.contains("service unavailable") == true)
    }

    // Web: 'should block exhausted exception paths without writing pending retry
    // metadata first'. The send succeeds, recording it fails once, and the retry that
    // is counted instead reaches the limit.
    @Test func shouldBlockExhaustedExceptionPathsWithoutWritingPendingRetryMetadataFirst() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.tagCreate(store)
        let mutation = try SyncKit.mutationId(ofOnlyEntryFor: id, in: store)
        try SyncKit.setEntry(store, mutation, retryCount: 4)
        let failures = MainActorBox(NSLock())
        nonisolated(unsafe) var thrown = 0
        store.beforeRecordingOutcome = { _ in
            try failures.value.withLock {
                thrown += 1
                if thrown == 1 { throw ExpectedTestError(description: "remove failed") }
            }
        }
        let result = try await SyncKit.drain(store, FakeTransport()).drain()
        #expect(result.failed == 0)
        #expect(result.blocked == 1)
        #expect(result.errors.count == 1)
        let entry = try #require(try SyncKit.entry(store, mutation))
        #expect(entry.retryCount == 5)
        #expect(entry.status == "blocked")
        #expect(entry.lastError?.contains("remove failed") == true)
    }

    // Web: 'should block non-retryable failures instead of dropping them'
    @Test func shouldBlockNonRetryableFailuresInsteadOfDroppingThem() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        try SyncKit.createNote(in: store)
        let transport = FakeTransport { _, _ in .failed(.server(status: 400, code: nil, message: "permission denied")) }
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.failed == 0)
        #expect(result.blocked == 1)
        let entry = try #require(try store.queueEntries().first)
        #expect(entry.status == "blocked")
        #expect(entry.retryCount == 1)
        #expect(entry.lastError?.contains("permission denied") == true)
    }

    // Web: 'does not retry a server error merely because its message says network'
    @Test func doesNotRetryAServerErrorMerelyBecauseItsMessageSaysNetwork() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        try SyncKit.createNote(in: store)
        let transport = FakeTransport { _, _ in .failed(.server(status: nil, code: "42501", message: "network access is forbidden by policy")) }
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.failed == 0)
        #expect(result.blocked == 1)
        #expect(try store.queueEntries().first?.status == "blocked")
    }

    // Web: 'does not suppress a delete error whose message says 0 rows'
    @Test func doesNotSuppressADeleteErrorWhoseMessageSays0Rows() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        try store.enqueue(.delete, entityType: .note, entityId: SyncKit.id(), payload: "{}", at: SyncKit.now)
        let transport = FakeTransport { _, _ in .failed(.server(status: nil, code: "42501", message: "permission denied after 0 rows")) }
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == 0)
        #expect(result.blocked == 1)
        #expect(try store.queueEntries().first?.lastError?.contains("42501") == true)
    }

    // Web: 'should block stale non-create entries older than 24 hours', through the drain.
    @Test func theDrainBlocksStaleEntriesBeforeSendingAndDoesNotSendThem() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let stale = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, stale, retryCount: 3, createdAt: SyncKit.now.addingTimeInterval(-48 * SyncKit.hour))
        let note = try SyncKit.createNote(in: store)
        let oldCreate = try SyncKit.mutationId(ofOnlyEntryFor: note, in: store)
        try SyncKit.setEntry(store, oldCreate, retryCount: 4, createdAt: SyncKit.now.addingTimeInterval(-48 * SyncKit.hour))
        let transport = FakeTransport()
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.blocked == 1)
        #expect(result.processed == 1)
        #expect(transport.sentMutationIds == [oldCreate])
        #expect(try SyncKit.entry(store, stale)?.status == "blocked")
    }

    // Web: 'should deduplicate concurrent processQueue calls'
    @Test func shouldDeduplicateConcurrentProcessQueueCalls() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        for _ in 0..<3 { try SyncKit.tagCreate(store) }
        let transport = FakeTransport { _, _ in
            try? await Task.sleep(for: .milliseconds(30))
            return .processed
        }
        let drain = SyncKit.drain(store, transport)
        async let first = drain.drain()
        async let second = drain.drain()
        let (a, b) = try await (first, second)
        #expect(a == b)
        #expect(a.processed == 3)
        #expect(transport.sent.count == 3)
        #expect(Set(transport.sentMutationIds).count == 3)
    }

    // processNoteTagOperation: 23505 on a note_tags insert is ignored; 23503 retries.
    @Test func aDuplicateLinkIsDoneAndAMissingParentRetries() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let duplicate = try SyncKit.addTag(store, noteId: SyncKit.id(), tagId: SyncKit.id())
        let racing = try SyncKit.addTag(store, noteId: SyncKit.id(), tagId: SyncKit.id())
        let tag = try SyncKit.tagCreate(store)
        let tagMutation = try SyncKit.mutationId(ofOnlyEntryFor: tag, in: store)
        let transport = FakeTransport { entry, _ in
            switch entry.clientMutationId {
            case duplicate, tagMutation: .failed(.server(status: 409, code: "23505", message: "duplicate key"))
            default: .failed(.server(status: 409, code: "23503", message: "foreign key"))
            }
        }
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == 1)
        #expect(result.failed == 1)
        // 23505 on a tag create is not ignored: that is the cross-device name clash 168-2
        // handles. Until then it blocks.
        #expect(result.blocked == 1)
        #expect(try SyncKit.entry(store, duplicate) == nil)
        #expect(try SyncKit.entry(store, racing)?.retryCount == 1)
        #expect(try SyncKit.entry(store, racing)?.status == "pending")
        #expect(try SyncKit.entry(store, tagMutation)?.status == "blocked")
    }

    @Test func aConflictRemovesTheEntryAndIsCounted() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        try SyncKit.pin(store, noteId: SyncKit.id())
        let result = try await SyncKit.drain(store, FakeTransport { _, _ in .conflict }).drain()
        #expect(result.conflicts == 1)
        #expect(try store.queueEntries().isEmpty)
    }

    @Test func aRetryWaitsOutItsDelayAndThenSendsOnce() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = try SyncKit.createNote(in: store)
        let link = try SyncKit.addTag(store, noteId: note, tagId: SyncKit.id())
        let transport = FakeTransport { entry, attempt in
            entry.entityType == "note" && attempt == 1 ? .failed(.server(status: 503, code: nil, message: "busy")) : .processed
        }
        let policy = RetryPolicy(baseMilliseconds: 10_000, maxMilliseconds: 60_000)
        let first = try await SyncKit.drain(store, transport, policy: policy).drain()
        // The web sends the link anyway; its parent failing makes it a 23503 retry there.
        #expect(first.failed == 1)
        #expect(first.processed == 1)
        #expect(first.nextAttemptAt == LocalNoteDatabase.milliseconds(SyncKit.now) + 10_000)
        _ = link

        // Re-queue a link for the note: while the note waits, the link waits with it.
        let laterLink = try SyncKit.addTag(store, noteId: note, tagId: SyncKit.id())
        let early = try await SyncKit.drain(store, transport, policy: policy, at: SyncKit.now.addingTimeInterval(5)).drain()
        #expect(early.held == 2)
        #expect(early.processed == 0)
        #expect(transport.sent.count == 2)

        let due = try await SyncKit.drain(store, transport, policy: policy, at: SyncKit.now.addingTimeInterval(11)).drain()
        #expect(due.processed == 2)
        #expect(transport.sent.filter { $0.entityType == "note" }.count == 2)
        #expect(transport.sentMutationIds.filter { $0 == laterLink }.count == 1)
        #expect(try store.queueEntries().isEmpty)
    }

    /// No answer uses up no try, so nothing ends these on its own. The wait between them
    /// grows to a minute, and the connection coming back ends it at once.
    @Test func unansweredSendsWaitLongerEachTimeAndGoAtOnceWhenTheConnectionIsBack() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let id = try SyncKit.pin(store, noteId: SyncKit.id())
        let online = Counter(), later = Counter()
        let transport = FakeTransport { _, _ in
            online.value > 0 ? .processed : .failed(SyncFailure(urlError: .cannotConnectToHost, message: "Fake down"))
        }
        let drain = SyncDrain(store: store, transport: transport, policy: .standard, now: { SyncKit.now.addingTimeInterval(TimeInterval(later.value)) })
        var sent = 0
        for wait in [5, 10, 20, 40, 60, 60, 60] {
            let tried = try await drain.drain()
            sent += 1
            #expect(tried.failed == 1)
            #expect(tried.nextAttemptAt == LocalNoteDatabase.milliseconds(SyncKit.now.addingTimeInterval(TimeInterval(later.value + wait))))
            for _ in 1..<wait { later.add() }
            let early = try await drain.drain()
            #expect(early.held == 1 && transport.sent.count == sent, "a second before its time it waits")
            later.add()
        }
        _ = try await drain.drain()
        #expect(try SyncKit.entry(store, id)?.retryCount == 0)

        online.add()
        #expect(try await drain.drain().held == 1)
        drain.connectionReturned()
        #expect(try await drain.drain().processed == 1)
        #expect(try store.queueEntries().isEmpty)
    }
}

@Suite("Sync drain: where it must not fire")
struct SyncDrainShouldNotFireTests {
    // MARK: Permission

    // The editing switch is on. These two read it as off (`withSwitchOff`), so a flip
    // back finds the drain's guard tested. Switch on: `RealAccountEditingTests`.

    @Test func switchOffANonTestAccountsDrainSendsRetriesAndBlocksNothing() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for setting in [TestAccountSetting.none.withSwitchOff, Kit.testAccount.withSwitchOff] {
            let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.otherUser, testAccount: setting, directory: directory)
            // Entries that got there somehow: written straight into the table.
            try await store.queue.write { db in
                try db.execute(sql: "DELETE FROM syncQueue")
                for (op, retries, age) in [("pin", 0, 0.0), ("update", 3, 48.0)] {
                    try LocalNoteDatabase.insertQueueEntry(db, operation: op, entityType: "tag", entityId: SyncKit.id(), payload: "{}", at: LocalNoteDatabase.milliseconds(SyncKit.now.addingTimeInterval(-age * SyncKit.hour)))
                    try db.execute(sql: "UPDATE syncQueue SET retryCount = ? WHERE id = last_insert_rowid()", arguments: [retries])
                }
                try db.execute(sql: "UPDATE syncQueue SET status = 'blocked' WHERE operation = 'pin'")
            }
            let before = try store.queueEntries()
            let transport = FakeTransport(userId: Kit.otherUser)
            await #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) {
                try await SyncKit.drain(store, transport).drain()
            }
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.blockStaleEntries(at: SyncKit.now) }
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.retryBlockedEntries(at: SyncKit.now) }
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try SyncKit.tagCreate(store) }
            let entry = before[0]
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) {
                try store.recordOutcome(.processed, for: entry, at: SyncKit.now)
            }
            #expect(transport.sent.isEmpty)
            #expect(try store.queueEntries() == before)
        }
    }

    @Test func switchOffWithNoTestAccountNoStoreAndSoNoQueueFileIsMade() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // The drain needs a store, and a store cannot be opened without permission.
        for (user, setting) in [(Kit.testUser, TestAccountSetting.none.withSwitchOff), (Kit.otherUser, Kit.testAccount.withSwitchOff)] {
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) {
                try LocalNoteDatabase.open(userId: user, testAccount: setting, directory: directory)
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    // MARK: Failures keep every entry

    @Test func aFailedBatchDoesNotDropReorderOrDuplicateAnEntry() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let tags = try (0..<5).map { _ in try SyncKit.tagCreate(store) }
        let failing = Set([tags[1], tags[3]])
        let before = try store.queueEntries()
        let transport = FakeTransport { entry, _ in
            failing.contains(entry.entityId) ? .failed(.server(status: 500, code: nil, message: "boom")) : .processed
        }
        let first = try await SyncKit.drain(store, transport).drain()
        #expect(first.processed == 3)
        #expect(first.failed == 2)
        // The two that failed are still there, once each, in their order, with their ids.
        let left = try store.queueEntries()
        #expect(left.map(\.clientMutationId) == before.filter { failing.contains($0.entityId) }.map(\.clientMutationId))
        #expect(left.map(\.id) == before.filter { failing.contains($0.entityId) }.map(\.id))
        #expect(left.allSatisfy { $0.retryCount == 1 && $0.status == "pending" && $0.payload == #"{"name":"Fake","color":"gold"}"# })

        // A retry sends each failed entry once, and nothing that already went.
        let retry = FakeTransport()
        let second = try await SyncKit.drain(store, retry).drain()
        #expect(second.processed == 2)
        #expect(retry.sentMutationIds.count == 2)
        #expect(Set(retry.sentMutationIds) == Set(left.map(\.clientMutationId)))
        #expect(try store.queueEntries().isEmpty)
    }

    @Test func aDelayedParentFinishesBeforeItsLinkStartsAndBatchesRunInTurn() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = try SyncKit.createNote(in: store)
        let tag = try SyncKit.tagCreate(store)
        try SyncKit.addTag(store, noteId: note, tagId: tag)
        try SyncKit.pin(store, noteId: note)
        try store.enqueue(.softDelete, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
        let transport = FakeTransport { entry, _ in
            if entry.entityType == "note", entry.operation == "create" {
                try? await Task.sleep(for: .milliseconds(80))
            }
            return .processed
        }
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == 5)
        let events = transport.events
        func index(_ event: String) -> Int { events.firstIndex(of: event)! }
        let noteKey = "note:\(note)", linkKey = "noteTag:\(note):\(tag)"
        // Batches: [note create, tag create], [pin, soft_delete] split as one entity
        // twice: [pin], [soft_delete], then [link].
        #expect(index("end \(noteKey)") < index("start \(linkKey)"))
        #expect(index("end tag:\(tag)") < index("start \(linkKey)"))
        // Two writes to one note never overlap.
        let noteEvents = events.filter { $0.hasSuffix(" \(noteKey)") }
        #expect(noteEvents == ["start \(noteKey)", "end \(noteKey)", "start \(noteKey)", "end \(noteKey)", "start \(noteKey)", "end \(noteKey)"])
        // Batch N+1 starts only after every entry of batch N has ended.
        #expect(transport.maxInFlight <= 2)
    }

    @Test func aCrashBetweenSentAndMarkedDoneKeepsTheEntryAndTheNextLaunchSendsItOnce() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var store: LocalNoteDatabase? = try Kit.open(directory)
        let note = try SyncKit.createNote(in: store!)
        let before = try store!.queueEntries()
        // Nothing after the send reaches the disk: every outcome write fails, as if the
        // process died between the server's answer and the queue update.
        store!.beforeRecordingOutcome = { _ in throw ExpectedTestError(description: "process killed") }
        let transport = FakeTransport()
        let crashed = try await SyncKit.drain(store!, transport).drain()
        #expect(transport.sent.count == 1)
        #expect(crashed.processed == 0)
        #expect(crashed.untouched == 1)
        #expect(try store!.queueEntries() == before)

        // Next launch: a fresh store on the same file. The entry is pending as it was,
        // retry count 0, and the next drain sends it again, once. The repeat is safe
        // because creates check for the row first and updates filter on updated_at (168-2).
        store = nil
        let relaunched = try Kit.open(directory)
        #expect(try relaunched.queueEntries() == before)
        let next = FakeTransport()
        let result = try await SyncKit.drain(relaunched, next).drain()
        #expect(result.processed == 1)
        #expect(next.sent.map(\.entityId) == [note])
        #expect(next.sentMutationIds == before.map(\.clientMutationId))
        #expect(try relaunched.queueEntries().isEmpty)
    }

    @Test func anEntryCompactedAwayWhileInFlightIsNotBroughtBack() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = SyncKit.id()
        let first = try SyncKit.pin(store, noteId: note)
        let box = MainActorBox(store)
        nonisolated(unsafe) var replacement = ""
        let transport = FakeTransport { entry, _ in
            // A newer pin arrives while the first is being sent; compaction removes it.
            if entry.clientMutationId == first {
                replacement = (try? SyncKit.pin(box.value, noteId: note)) ?? ""
            }
            return .failed(.server(status: 503, code: nil, message: "busy"))
        }
        _ = try await SyncKit.drain(store, transport).drain()
        let left = try store.queueEntries()
        #expect(left.map(\.clientMutationId) == [replacement])
        #expect(left.first?.retryCount == 0)
    }

    // MARK: Lock, auto-lock, sign-out

    /// `AppSession.lock()`, auto-lock (which calls `lock()`) and sign-out all end in
    /// `VaultKeyHolder.clear()`, so this is the one hook.
    @MainActor @Test func aLockDuringADrainStopsItAndLeavesEveryOtherEntryAsItWas() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let key = Kit.key()
        let phrase = "Quiet heron 168-1 lock phrase"
        let notes = try (0..<4).map { index in try SyncKit.createNote(in: store, title: "\(phrase) \(index)", html: "<p>\(phrase) body</p>", key: key) }
        let before = try store.queueEntries()
        let holder = VaultKeyHolder()
        holder.hold(key, for: Kit.testUser)
        let boxed = MainActorBox(holder)
        let transport = FakeTransport { entry, _ in
            if entry.entityId == notes[1] {
                await MainActor.run { boxed.value.clear() }
                // The send was in flight when the lock came: the task is cancelled.
                return Task.isCancelled ? .failed(.cancelled) : .processed
            }
            return .processed
        }
        let drain = SyncDrain(store: store, transport: transport, policy: .immediate, concurrencyLimit: 1, now: { SyncKit.now })
        let observation = drain.stopOnKeyClear(holder)
        defer { observation.cancel() }
        let result = try await drain.drain()

        #expect(result.stopped)
        #expect(result.processed == 1)
        #expect(result.untouched == 3)
        #expect(transport.sent.map(\.entityId) == [notes[0], notes[1]])
        // The first is done. The cancelled one and the two never started are exactly as
        // they were: no retry counted, no attempt time, nothing half-marked.
        #expect(try store.queueEntries() == Array(before.dropFirst()))
        #expect(holder.isEmpty)
        // Nothing decrypted reached any file.
        for (url, data) in Kit.allFiles(under: directory) {
            #expect(!Kit.contains(data, phrase), "plaintext in \(url.lastPathComponent)")
        }

        // After the next unlock, a fresh drain sends the rest, each once.
        let again = FakeTransport()
        let rest = try await SyncDrain(store: store, transport: again, policy: .immediate, now: { SyncKit.now }).drain()
        #expect(rest.processed == 3)
        // One batch, sent at once, so compare as sets; the count shows none went twice.
        #expect(again.sentMutationIds.count == 3)
        #expect(Set(again.sentMutationIds) == Set(before.dropFirst().map(\.clientMutationId)))
    }

    @MainActor @Test func aLockAfterASendCompletedStillRecordsThatSend() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let tags = try (0..<3).map { _ in try SyncKit.tagCreate(store) }
        let holder = VaultKeyHolder()
        holder.hold(Kit.key(), for: Kit.testUser)
        let boxed = MainActorBox(holder)
        let transport = FakeTransport { entry, _ in
            if entry.entityId == tags[0] { await MainActor.run { boxed.value.clear() } }
            // The server had already answered.
            return .processed
        }
        let drain = SyncDrain(store: store, transport: transport, policy: .immediate, concurrencyLimit: 1, now: { SyncKit.now })
        let observation = drain.stopOnKeyClear(holder)
        defer { observation.cancel() }
        let result = try await drain.drain()
        #expect(result.stopped)
        #expect(result.processed == 1)
        #expect(try store.queueEntries().map(\.entityId) == [tags[1], tags[2]])
        #expect(try store.queueEntries().allSatisfy { $0.retryCount == 0 && $0.lastAttemptAt == nil })
    }

    @Test func aStopBeforeTheNextBatchSendsNothingMore() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = SyncKit.id()
        try SyncKit.pin(store, noteId: note)
        try store.enqueue(.softDelete, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
        let box = MainActorBox(NSLock())
        nonisolated(unsafe) var drainRef: SyncDrain?
        let transport = FakeTransport { _, _ in
            box.value.withLock { drainRef }?.stop()
            return .processed
        }
        let drain = SyncKit.drain(store, transport)
        box.value.withLock { drainRef = drain }
        let result = try await drain.drain()
        #expect(result.stopped)
        #expect(result.processed == 1)
        #expect(result.untouched == 1)
        #expect(transport.sent.count == 1)
        #expect(try store.queueEntries().map(\.operation) == ["soft_delete"])
    }

    /// `drain(stopWhen:)`, the hook the sync engine stops a push through: true before
    /// the start sends nothing; true after the first batch stops before the next.
    @Test func drainStopWhenStopsBeforeTheFirstOrTheNextBatch() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try Kit.open(directory)
        let note = SyncKit.id()
        try SyncKit.pin(store, noteId: note)
        try store.enqueue(.softDelete, entityType: .note, entityId: note, payload: "{}", at: SyncKit.now)
        let transport = FakeTransport()
        let drain = SyncKit.drain(store, transport)

        let before = try await drain.drain(stopWhen: { true })
        #expect(before.stopped)
        #expect(before.processed == 0)
        #expect(transport.sent.isEmpty)

        let afterOne = try await drain.drain(stopWhen: { transport.sent.count >= 1 })
        #expect(afterOne.stopped)
        #expect(afterOne.processed == 1)
        #expect(transport.sent.count == 1)
        #expect(try store.queueEntries().map(\.operation) == ["soft_delete"])

        let unstopped = try await drain.drain(stopWhen: { false })
        #expect(!unstopped.stopped)
        #expect(try store.queueEntries().isEmpty)
    }

    // MARK: Users

    @Test func aSecondUsersDrainNeverSeesTheFirstUsersQueue() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try Kit.open(directory)
        try SyncKit.createNote(in: first)
        try SyncKit.tagCreate(first)
        let firstQueue = try first.queueEntries()

        let both = TestAccountSetting(userId: Kit.otherUser)
        let second = try LocalNoteDatabase.open(userId: Kit.otherUser, testAccount: both, directory: directory)
        let transport = FakeTransport(userId: Kit.otherUser)
        let result = try await SyncKit.drain(second, transport).drain()
        #expect(result == DrainResult())
        #expect(transport.sent.isEmpty)
        #expect(try first.queueEntries() == firstQueue)

        // A transport for the other user is refused before anything is read or sent.
        let wrong = FakeTransport(userId: Kit.otherUser)
        await #expect(throws: LocalNoteDatabase.Failure.transportForAnotherUser) {
            try await SyncKit.drain(first, wrong).drain()
        }
        #expect(wrong.sent.isEmpty)
        #expect(try first.queueEntries() == firstQueue)
    }

    // MARK: Schema guard

    @Test func aDatabaseBehindStopsEveryWriteAndChangesNothingOnDisk() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = SchemaGate()
        let store = try LocalNoteDatabase.open(userId: Kit.testUser, testAccount: Kit.testAccount, directory: directory, schemaGate: gate)
        let note = try SyncKit.createNote(in: store)
        let blocked = try SyncKit.pin(store, noteId: note)
        try SyncKit.setEntry(store, blocked, status: "blocked")
        let stale = try SyncKit.pin(store, noteId: SyncKit.id())
        try SyncKit.setEntry(store, stale, retryCount: 3, createdAt: SyncKit.now.addingTimeInterval(-48 * SyncKit.hour))

        gate.update(SchemaGuard.classify(.version(0)))
        let filesBefore = Kit.allFiles(under: directory).map(\.1)
        let behind = LocalNoteDatabase.Failure.databaseBehind(appliedVersion: 0, requiredVersion: SchemaGuard.requiredVersion)

        let transport = FakeTransport()
        await #expect(throws: behind) { try await SyncKit.drain(store, transport).drain() }
        #expect(throws: behind) { try SyncKit.createNote(in: store) }
        #expect(throws: behind) {
            let existing = Kit.existing("<p>x</p>", noteId: LowercaseUUID(note)!)
            try store.apply(Kit.write("t", "<p>y</p>", for: existing, key: Kit.key()))
        }
        #expect(throws: behind) { try SyncKit.tagCreate(store) }
        #expect(throws: behind) { try store.blockStaleEntries(at: SyncKit.now) }
        #expect(throws: behind) { try store.retryBlockedEntries(at: SyncKit.now) }
        #expect(throws: behind) { try store.recordOutcome(.processed, for: store.queueEntries()[0], at: SyncKit.now) }
        #expect(transport.sent.isEmpty)
        #expect(Kit.allFiles(under: directory).map(\.1) == filesBefore)

        // Unknown (offline, unreachable) fails open, as on the web.
        gate.update(SchemaGuard.classify(.offline))
        let result = try await SyncKit.drain(store, transport).drain()
        #expect(result.processed == 1)
        #expect(result.blocked == 1)
    }

    @Test func aGateThatClosesBetweenSendsIsCheckedBeforeTheNextSend() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = SchemaGate(.ok(appliedVersion: 1))
        let store = try LocalNoteDatabase.open(userId: Kit.testUser, testAccount: Kit.testAccount, directory: directory, schemaGate: gate)
        let tags = try (0..<3).map { _ in try SyncKit.tagCreate(store) }
        // The gate closes after the first outcome passed its check, inside its write:
        // that outcome is recorded, and no stop has been asked for.
        store.beforeRecordingOutcome = { _ in gate.update(.databaseBehind(appliedVersion: 0, requiredVersion: 1)) }
        let transport = FakeTransport()
        let drain = SyncDrain(store: store, transport: transport, policy: .immediate, concurrencyLimit: 1, now: { SyncKit.now })
        let result = try await drain.drain()
        #expect(transport.sent.map(\.entityId) == [tags[0]])
        #expect(result.processed == 1)
        #expect(result.untouched == 2)
        #expect(result.stopped)
        #expect(try store.queueEntries().map(\.entityId) == [tags[1], tags[2]])
    }

    @Test func aGateThatClosesDuringADrainStopsItAndRecordsNothingMore() async throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = SchemaGate(.ok(appliedVersion: 1))
        let store = try LocalNoteDatabase.open(userId: Kit.testUser, testAccount: Kit.testAccount, directory: directory, schemaGate: gate)
        let tags = try (0..<3).map { _ in try SyncKit.tagCreate(store) }
        let before = try store.queueEntries()
        let transport = FakeTransport { entry, _ in
            if entry.entityId == tags[0] { gate.update(.databaseBehind(appliedVersion: 0, requiredVersion: 1)) }
            return .processed
        }
        let drain = SyncDrain(store: store, transport: transport, policy: .immediate, concurrencyLimit: 1, now: { SyncKit.now })
        let result = try await drain.drain()
        #expect(result.stopped)
        #expect(result.processed == 0)
        #expect(result.untouched == 3)
        #expect(transport.sent.count == 1)
        // The first was sent but not recorded; it is sent again once the gate opens.
        #expect(try store.queueEntries() == before)
    }
}
