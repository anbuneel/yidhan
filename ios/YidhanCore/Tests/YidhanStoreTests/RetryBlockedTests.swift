import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// "Retry blocked changes", where it should fire. Every id, title, tag name and word
// here is made up.

@MainActor
@Suite("Retry blocked changes", .serialized)
struct RetryBlockedTests {
    @Test func aBlockedWriteShowsItsLineAndARetryLandsItAndTheLineGoes() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let model = SyncStatusModel(session: harness.session)
        #expect(model.line == .hidden)
        let tagId = try await harness.blockedTag()
        // The push that blocked it moved the line: no refresh by hand, no timer.
        await harness.eventually { model.line != .hidden }
        #expect(model.line.text == "1 change blocked: The server refused this change. It needs attention from the app owner.")
        #expect(model.line.offersRetry)
        #expect(harness.fake.tagsById[tagId] == nil)

        #expect(await model.retry() == .sent(retried: 1, blockedAgain: 0))
        #expect(harness.fake.tagsById[tagId]?.name == "Fake blocked")
        #expect(model.line == .hidden)
        #expect(harness.queue.isEmpty)
    }

    @Test func theStaleRuleGetsThePlainUnknownSentence() {
        // The web's stale text matches none of its patterns either.
        #expect(BlockedReason.describe(LocalNoteDatabase.staleEntryMessage) == BlockedReason.unknown)
    }

    /// 172-1: a tag create waits on this device's own blocked rename or delete of the tag
    /// holding its name. One retry lands both, the rename or delete first, and the new
    /// tag keeps its link.
    @Test(arguments: [false, true])
    func aBlockedRenameOrDeleteAndTheCreateWaitingOnItBothLandAfterOneRetry(rename: Bool) async throws {
        // Half a second between tries. The retry timer only waits for a time still ahead;
        // on a slow runner a 20 ms delay has passed before the timer is set, and the link
        // would never be tried again.
        let harness = try await HostHarness(retryPolicy: RetryPolicy(baseMilliseconds: 500, maxMilliseconds: 500))
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let old = try actions.createTag(named: "Fake work").get()
        await harness.session.settle()
        #expect(harness.fake.tagsById[old.id]?.name == "Fake work")
        let model = SyncStatusModel(session: harness.session)

        await harness.goOffline()
        if rename {
            try actions.renameTag(old, to: "Fake archive").get()
        } else {
            #expect(actions.deleteTag(old))
        }
        // That write has run out of retries: it will not go by itself.
        try harness.block(where: "entityType = 'tag' AND entityId = '\(old.id)'")
        let new = try actions.createTag(named: "Fake work").get()
        #expect(actions.toggleTag(new.id, onNote: noteId))
        let mark = harness.fake.restRequests.count

        // Back online: the create waits on the blocked write and blocks; the link waits
        // on the create and blocks after its retries.
        harness.reachability.report(true)
        await harness.eventually { model.queue.pending == 0 && model.queue.blocked == 3 && !harness.session.isSyncing }
        #expect(model.queue.blocked == 3)
        // The most recently blocked entry gives the reason, as on the web: the link.
        #expect(model.line.text == "3 changes blocked: Waiting for a related note to finish syncing.")
        #expect(harness.fake.tagsById[new.id] == nil)
        #expect(harness.fake.tagsById[old.id]?.name == "Fake work")

        // One tap.
        let outcome = await model.retry()
        #expect(outcome == .sent(retried: 3, blockedAgain: 0))
        // The create may wait once more for the rename or delete; the retry timer sends it.
        await harness.eventually { harness.queue.isEmpty && !harness.session.isSyncing }

        #expect(harness.queue.isEmpty)
        #expect(model.line == .hidden)
        if rename {
            #expect(harness.fake.tagsById[old.id]?.name == "Fake archive")
        } else {
            #expect(harness.fake.tagsById[old.id] == nil)
        }
        #expect(harness.fake.tagsById[new.id]?.name == "Fake work")
        #expect(harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == new.id }, "the new tag keeps its link")
        #expect(!harness.fake.links.contains { $0.tagId == old.id })
        // The rename or delete reached the server before the create that landed.
        let sent = Array(harness.fake.restRequests.dropFirst(mark))
        let oldWrite = try #require(sent.firstIndex { $0.table == "tags" && $0.method == (rename ? "PATCH" : "DELETE") })
        let landed = try #require(sent.lastIndex { $0.table == "tags" && $0.method == "POST" })
        #expect(oldWrite < landed)
        #expect(try harness.libraryNote(noteId.value).tags.map(\.name) == ["Fake work"])
    }

    @Test func heldForConflictEntriesAreNotCountedAsBlocked() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = try await harness.syncedNote()
        let model = SyncStatusModel(session: harness.session)
        await harness.goOffline()
        try harness.putInConflict(noteId)
        try harness.insertEntry("pin", "note", noteId, status: "blocked", retryCount: 5, lastError: "[42501] Fake")
        try harness.insertEntry("soft_delete", "note", noteId, payload: "{\"deleted_at\":null}")
        harness.reachability.report(true)
        await harness.eventually { !harness.session.networkOffline }
        await harness.session.settle()
        model.refresh()
        #expect(model.queue.blocked == 0)
        #expect(model.queue.pending == 0)
        #expect(model.queue.heldForConflict == 2)
        #expect(model.line == .hidden, "the notes carry the conflict marker; the line shows nothing")
        #expect(await model.retry() == .notStarted(.nothingBlocked))
        #expect(harness.queue.filter { $0.status == "blocked" }.count == 1, "the held entry stays as it was")
    }

    @Test func pendingWorkThatDoesNotMoveShowsAfterThirtySeconds() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var clock = Date()
        let model = SyncStatusModel(session: harness.session, now: { clock })
        // The server answers 503: the create stays pending in its retry delay.
        harness.fake.script(.pgError(503, code: "XX000", message: "Fake unavailable")) { $0.method == "POST" && $0.table == "tags" }
        _ = try harness.actions().createTag(named: "Fake slow").get()
        await harness.session.settle()
        model.refresh()
        #expect(model.queue.pending == 1)
        #expect(model.line == .hidden, "pending under 30 seconds is not shown")
        clock = clock.addingTimeInterval(30)
        model.refresh()
        #expect(model.line == .pending(count: 1))
        #expect(model.line.text == "1 pending")
    }
}
