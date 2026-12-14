import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The second review of "Retry blocked changes" (PR 356): one test per finding, each
// failing without its fix. Every id, title, tag name and word here is made up.

@MainActor
@Suite("Retry blocked changes: second review", .serialized)
struct RetryBlockedReviewTests {
    static let short = RetryPolicy(baseMilliseconds: 20, maxMilliseconds: 20)

    // MARK: 1. A retry time that ran out during the push

    /// The create fails in batch 1. The link in batch 2 is held at the server well past
    /// the create's 20 ms delay, so when the push ends that time is already past. The
    /// create must still get its next attempt.
    @Test func aFailureWhoseDelayRunsOutDuringThePushIsStillRetried() async throws {
        let harness = try await HostHarness(retryPolicy: Self.short)
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let linked = try actions.createTag(named: "Fake linked").get()
        await harness.session.settle()

        await harness.goOffline()
        let slow = try actions.createTag(named: "Fake slow").get()
        #expect(actions.toggleTag(linked.id, onNote: noteId))
        harness.fake.script(.pgError(503, code: "XX000", message: "Fake unavailable")) { $0.method == "POST" && $0.table == "tags" }
        let link = harness.fake.hold { $0.method == "POST" && $0.table == "note_tags" }
        let retries = harness.session.retryRuns

        harness.reachability.report(true)
        await link.untilArrived()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(harness.queue.first { $0.entityId == slow.id }?.retryCount == 1, "the create failed once")
        link.open()

        await harness.eventually { harness.queue.isEmpty && !harness.session.isSyncing }
        #expect(harness.queue.isEmpty, "the failed create went again by itself")
        #expect(harness.session.retryRuns > retries)
        #expect(harness.fake.tagsById[slow.id]?.name == "Fake slow")
    }

    /// The other side of the rule. Batch 1 fails and would be due again in 20 ms; then
    /// the server refuses the session in batch 2. That drain gives no retry time: a push
    /// now would only be refused again. No timer, no request.
    @Test func aDrainEndedByARefusedSessionStartsNoRetry() async throws {
        let harness = try await HostHarness(retryPolicy: Self.short)
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let linked = try actions.createTag(named: "Fake linked").get()
        await harness.session.settle()

        await harness.goOffline()
        _ = try actions.createTag(named: "Fake once").get()
        #expect(actions.toggleTag(linked.id, onNote: noteId))
        harness.fake.script(.pgError(503, code: "XX000", message: "Fake unavailable")) { $0.method == "POST" && $0.table == "tags" }
        let create = harness.fake.hold { $0.method == "POST" && $0.table == "tags" }
        let retries = harness.session.retryRuns

        harness.reachability.report(true)
        await create.untilArrived()
        // The session ends while batch 1 is out: batch 2 is refused. Its token refresh
        // is held well past batch 1's 20 ms delay, so that time is past when the drain
        // ends, and only the drain's own retry time could ask again.
        harness.fake.revokeAll(userId: Kit.testUser)
        if let token = harness.write.accessToken { harness.fake.expire(token: token) }
        let refresh = harness.fake.hold { $0.method == "POST" && $0.path == "/auth/v1/token" }
        create.open()
        await refresh.untilArrived()
        try? await Task.sleep(for: .milliseconds(150))
        refresh.open()
        await harness.eventually { harness.refusals > 0 && !harness.session.isSyncing }
        #expect(harness.refusals == 1)
        let sent = harness.fake.requests.count
        try? await Task.sleep(for: .milliseconds(600))
        #expect(harness.session.retryRuns == retries, "no retry timer after a refused session")
        #expect(harness.fake.requests.count == sent, "no request")
    }

    // MARK: 2. The 172-1 name clash, when this device's own write lands mid-batch

    /// A tag create clashes with a tag this device renamed or deleted. The create reads
    /// the holder; the test holds that answer. `landsFirst`: the rename or delete lands,
    /// and its queue entry goes, before the answer arrives, as a write sent beside the
    /// create can. Otherwise the answer arrives while the write is still queued. Either
    /// way the create never adopts the old tag, and the new tag keeps its link.
    @Test(arguments: [false, true], [false, true])
    func aTagCreateNeverAdoptsATagThisDeviceFreed(rename: Bool, landsFirst: Bool) async throws {
        let harness = try await HostHarness(retryPolicy: Self.short)
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let old = try actions.createTag(named: "Fake work").get()
        await harness.session.settle()
        let model = SyncStatusModel(session: harness.session)

        await harness.goOffline()
        if rename {
            try actions.renameTag(old, to: "Fake archive").get()
        } else {
            #expect(actions.deleteTag(old))
        }
        // Blocked, so the test, not the drain, decides when it lands.
        try harness.block(where: "entityType = 'tag' AND entityId = '\(old.id)'")
        let new = try actions.createTag(named: "Fake work").get()
        #expect(actions.toggleTag(new.id, onNote: noteId))
        let read = harness.fake.hold { $0.method == "GET" && $0.table == "tags" && $0.value("name") != nil }

        harness.reachability.report(true)
        await read.untilArrived()
        if landsFirst {
            try landOwnWrite(harness, old, rename: rename)
            read.open()
        } else {
            read.open()
            await harness.eventually { harness.queue.first { $0.entityId == new.id }?.status == "blocked" }
            #expect(harness.queue.first { $0.entityId == new.id }?.status == "blocked", "the create waits behind the queued write")
            #expect(try harness.store.tag(id: new.id) != nil, "and was not adopted away")
            try landOwnWrite(harness, old, rename: rename)
            await harness.session.settle()
            await harness.eventually { model.line.offersRetry }
            guard case .sent = await model.retry() else {
                Issue.record("the retry did not run")
                return
            }
        }

        await harness.eventually { harness.queue.isEmpty && !harness.session.isSyncing }
        #expect(harness.queue.isEmpty)
        #expect(harness.fake.tagsById[new.id]?.name == "Fake work", "the new tag reached the server")
        #expect(harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == new.id }, "with its link")
        #expect(!harness.fake.links.contains { $0.tagId == old.id })
        #expect(try harness.libraryNote(noteId.value).tags.map(\.id) == [new.id])
    }

    /// A rename onto a name this device freed. `readAfterLanding`: the rename is refused
    /// with `23505`, then this device's write lands before the holder is read, so no tag
    /// holds the name. Otherwise the holder is read first and the write lands before the
    /// queue is checked. Either way the rename goes again; it does not block.
    @Test(arguments: [false, true], [false, true])
    func aRenameOntoANameThisDeviceFreedIsRetriedNotBlocked(rename: Bool, readAfterLanding: Bool) async throws {
        let harness = try await HostHarness(retryPolicy: Self.short)
        await harness.unlockAndSettle()
        let actions = harness.actions()
        let old = try actions.createTag(named: "Fake work").get()
        let other = try actions.createTag(named: "Fake other").get()
        await harness.session.settle()
        #expect(harness.queue.isEmpty)

        await harness.goOffline()
        if rename {
            try actions.renameTag(old, to: "Fake archive").get()
        } else {
            #expect(actions.deleteTag(old))
        }
        try harness.block(where: "entityType = 'tag' AND entityId = '\(old.id)'")
        try actions.renameTag(other, to: "Fake work").get()
        let held = readAfterLanding
            ? harness.fake.hold { $0.method == "PATCH" && $0.table == "tags" }
            : harness.fake.hold { $0.method == "GET" && $0.table == "tags" && $0.value("name") != nil }

        harness.reachability.report(true)
        await held.untilArrived()
        try landOwnWrite(harness, old, rename: rename)
        held.open()

        await harness.eventually { harness.queue.isEmpty && !harness.session.isSyncing }
        #expect(harness.queue.isEmpty, "nothing blocked: \(harness.queue.map { "\($0.operation) \($0.status)" })")
        #expect(harness.fake.tagsById[other.id]?.name == "Fake work")
    }

    /// What this device's blocked rename or delete does when a drain sends it: the server
    /// applies it and the entry goes.
    private func landOwnWrite(_ harness: HostHarness, _ old: LibraryTag, rename: Bool) throws {
        if rename {
            var row = try #require(harness.fake.tagsById[old.id])
            row.name = "Fake archive"
            harness.fake.putTag(row)
        } else {
            harness.fake.otherDeviceDeletesTag(old.id)
        }
        try harness.store.queue.write { db in
            try db.execute(sql: "DELETE FROM syncQueue WHERE entityType = 'tag' AND entityId = ?", arguments: [old.id])
        }
    }

    // MARK: 3. A retry never sends a write the reader has since replaced

    enum Replaced: String, CaseIterable, CustomTestStringConvertible {
        case trashThenRestore, pinThenUnpin, addThenRemoveTag, renameTwice
        var testDescription: String { rawValue }
    }

    /// The older write blocks; the newer one, for the same thing, syncs. The blocked
    /// entry must not survive to be retried: if it did, the retry would put the server
    /// back on the state the reader replaced.
    @Test(arguments: Replaced.allCases)
    func aRetryNeverSendsAWriteTheReaderHasSinceReplaced(_ replaced: Replaced) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let tag = try actions.createTag(named: "Fake tag").get()
        await harness.session.settle()

        let older: @Sendable (WriteRequest) -> Bool = switch replaced {
        case .trashThenRestore, .pinThenUnpin: { $0.method == "PATCH" && $0.table == "notes" }
        case .addThenRemoveTag: { $0.method == "POST" && $0.table == "note_tags" }
        case .renameTwice: { $0.method == "PATCH" && $0.table == "tags" }
        }
        harness.fake.script(.pgError(403, code: "42501", message: "Fake refusal"), when: older)
        switch replaced {
        case .trashThenRestore: #expect(actions.moveToTrash(noteId: noteId))
        case .pinThenUnpin: #expect(actions.setPinned(noteId: noteId, pinned: true))
        case .addThenRemoveTag: #expect(actions.toggleTag(tag.id, onNote: noteId))
        case .renameTwice: try actions.renameTag(tag, to: "Fake first").get()
        }
        await harness.session.settle()
        #expect(harness.queue.map(\.status) == ["blocked"], "the older write blocked")

        switch replaced {
        case .trashThenRestore: #expect(actions.restore(noteId: noteId))
        case .pinThenUnpin: #expect(actions.setPinned(noteId: noteId, pinned: false))
        case .addThenRemoveTag: #expect(actions.toggleTag(tag.id, onNote: noteId))
        case .renameTwice: try actions.renameTag(tag, to: "Fake second").get()
        }
        await harness.session.settle()
        #expect(harness.queue.isEmpty, "the newer write replaced the blocked one and synced")

        let model = SyncStatusModel(session: harness.session)
        #expect(model.line == .hidden)
        let mark = harness.writeRequests.count
        #expect(await harness.session.retryBlockedChanges() == .notStarted(.nothingBlocked))
        await harness.session.settle()
        #expect(harness.writeRequests.count == mark, "nothing sent")

        switch replaced {
        case .trashThenRestore: #expect(harness.fake.note(noteId.value)?.deletedAt == nil)
        case .pinThenUnpin: #expect(harness.fake.note(noteId.value)?.pinned == false)
        case .addThenRemoveTag: #expect(!harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == tag.id })
        case .renameTwice: #expect(harness.fake.tagsById[tag.id]?.name == "Fake second")
        }
    }

    // MARK: 4. Where the retry ends

    /// The server refuses the session during the retry's push. It is reported once, the
    /// entries stay pending as the retry left them, nothing is blocked again, and nothing
    /// more is sent.
    @Test func theSessionEndingDuringARetryIsReportedAndSendsNothingMore() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        try await harness.blockedTag(named: "Fake one")
        try await harness.blockedTag(named: "Fake two")
        let model = SyncStatusModel(session: harness.session)
        await harness.eventually { model.queue.blocked == 2 }
        harness.fake.revokeAll(userId: Kit.testUser)
        if let token = harness.write.accessToken { harness.fake.expire(token: token) }

        _ = await model.retry()
        await harness.session.settle()
        #expect(harness.refusals == 1)
        #expect(harness.fake.tagsById.isEmpty, "nothing reached the server")
        #expect(harness.queue.allSatisfy { $0.status == "pending" && $0.retryCount == 0 && $0.lastError == nil })
        #expect(model.queue.blocked == 0)
        let sent = harness.fake.requests.count
        try? await Task.sleep(for: .milliseconds(400))
        #expect(harness.fake.requests.count == sent, "no request after the refusal")

        // What the app does next: lock. The line goes and a tap does nothing.
        harness.lock()
        #expect(model.line == .hidden)
        #expect(await model.retry() == .notStarted(.stopped))
        #expect(harness.fake.requests.count == sent)
    }

    enum Ending: String, CaseIterable, CustomTestStringConvertible {
        case lock, stop, close
        var testDescription: String { rawValue }
    }

    /// A tap after a lock, a stop or a close changes nothing and sends nothing.
    @Test(arguments: Ending.allCases)
    func aRetryAfterALockStopOrCloseChangesNothingAndSendsNothing(_ ending: Ending) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        try await harness.blockedTag()
        let session = harness.session
        let model = SyncStatusModel(session: session)
        #expect(model.line.offersRetry)
        let before = try session.store.queueEntries()

        switch ending {
        case .lock: harness.lock()
        case .stop: session.stopSync()
        case .close: session.close()
        }
        let mark = harness.fake.requests.count
        // The line follows the session on the next turn.
        await harness.eventually { model.line == .hidden }
        #expect(model.line == .hidden)
        #expect(await model.retry() == .notStarted(.stopped))
        #expect(await session.retryBlockedChanges() == .notStarted(.stopped))
        #expect(harness.fake.requests.count == mark, "no request")

        let after = ending == .stop ? try session.store.queueEntries() : try Kit.open(harness.directory).queueEntries()
        #expect(after == before, "the blocked entry is as it was")
    }

    /// A realtime delete from another device turns this device's blocked pin into a
    /// delete conflict. The entry is now held: not counted as blocked, no retry offered,
    /// and the line goes, without a refresh by hand.
    @Test func aRealtimeConflictTurnsABlockedEntryIntoAHeldOneAndTheLineHides() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = try await harness.syncedNote()
        let model = SyncStatusModel(session: harness.session)
        harness.fake.script(.pgError(403, code: "42501", message: "Fake refusal")) { $0.method == "PATCH" && $0.table == "notes" }
        #expect(harness.actions().setPinned(noteId: LowercaseUUID(noteId)!, pinned: true))
        await harness.eventually { model.queue.blocked == 1 }
        #expect(model.line == .blocked(count: 1, reason: BlockedReason.serverRefused, retry: .available))

        harness.fake.otherDeviceDeletes(noteId)
        #expect(harness.source.send(.noteDeleted(id: noteId)))
        await harness.eventually { model.queue.heldForConflict == 1 }
        #expect(try harness.store.noteConflict(noteId: noteId) != nil)
        #expect(model.queue.blocked == 0)
        #expect(model.queue.heldForConflict == 1)
        #expect(model.line == .hidden)
        #expect(!model.line.offersRetry)
        let mark = harness.writeRequests.count
        #expect(await model.retry() == .notStarted(.nothingBlocked))
        #expect(harness.writeRequests.count == mark)
        #expect(harness.queue.map(\.status) == ["blocked"], "the held entry is as it was")
    }
}
