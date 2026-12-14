import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// "Retry blocked changes", where it must NOT fire. Written before the cases where it
// should (CLAUDE.md, "Test where the feature should not fire"). Every id, title, tag
// name and word here is made up.

@MainActor
@Suite("Retry blocked changes: where it should not fire", .serialized)
struct RetryBlockedShouldNotFireTests {
    // MARK: Another account

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test(arguments: [TestAccountSetting.none.withSwitchOff, TestAccountSetting(userId: Kit.otherUser).withSwitchOff])
    func switchOffAnotherAccountHasNoSessionSoNoLineNoCountNoRetryAndNoRequest(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.fake.clearLog()
        #expect(!harness.unlock())
        // The line is built only over an open session; there is none to build it on.
        #expect(harness.host.session == nil)
        #expect(harness.files().isEmpty, "no database to count")
        #expect(harness.fake.restRequests.isEmpty)
        // A store opened by hand for that account refuses the retry's write.
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.testUser, testAccount: setting, directory: directory)
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.retryBlockedEntries(at: Kit.now) }
    }

    // MARK: Nothing blocked, or offline

    @Test func nothingBlockedOffersNoRetryAndATapSendsNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        _ = try await harness.syncedNote()
        let model = SyncStatusModel(session: harness.session)
        #expect(model.line == .hidden)
        #expect(!model.line.offersRetry)
        let mark = harness.fake.restRequests.count
        let pushes = harness.session.pushRuns
        #expect(await model.retry() == .notStarted(.nothingBlocked))
        #expect(await harness.session.retryBlockedChanges() == .notStarted(.nothingBlocked))
        await harness.session.settle()
        #expect(harness.fake.restRequests.count == mark)
        #expect(harness.session.pushRuns == pushes)
    }

    @Test func offlineTheControlIsOffAndATapSendsNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        try await harness.blockedTag()
        let model = SyncStatusModel(session: harness.session)
        await harness.goOffline()
        await harness.eventually { model.line.caption != nil }
        #expect(!model.line.offersRetry)
        #expect(model.line.retryTitle == nil)
        #expect(model.line.caption == "Reconnect to retry")
        let before = try harness.queueRows()
        let mark = harness.fake.restRequests.count
        #expect(await model.retry() == .notStarted(.offline))
        #expect(await harness.session.retryBlockedChanges() == .notStarted(.offline))
        await harness.session.settle()
        #expect(harness.fake.restRequests.count == mark, "no request")
        #expect(try harness.queueRows() == before, "the queue is as it was")
    }

    // MARK: One at a time

    @Test func aDoubleTapRunsOneRetryAndOnePush() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let tagId = try await harness.blockedTag()
        let model = SyncStatusModel(session: harness.session)
        await harness.eventually { model.line.offersRetry }
        let held = harness.fake.hold { $0.method == "POST" && $0.table == "tags" }
        let mark = harness.fake.restRequests.count
        let pushes = harness.session.pushRuns

        let first = Task { await model.retry() }
        await held.untilArrived()
        #expect(model.line.retryTitle == "Retrying...")
        #expect(!model.line.offersRetry)
        #expect(await model.retry() == .notStarted(.alreadyRunning))
        #expect(await harness.session.retryBlockedChanges() == .notStarted(.alreadyRunning))
        held.open()
        #expect(await first.value == .sent(retried: 1, blockedAgain: 0))
        await harness.session.settle()

        #expect(harness.session.pushRuns == pushes + 1, "one push")
        #expect(harness.count("POST", "tags", since: mark) == 1, "the tag was sent once")
        #expect(harness.fake.tagsById[tagId] != nil)
        #expect(model.line == .hidden)
    }

    @Test func aRetryWhileASyncRunsStartsNoSecondDrainAndSendsNothingTwice() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let tagId = try await harness.blockedTag()
        let model = SyncStatusModel(session: harness.session)
        // A pin's push is running, held at the server.
        let held = harness.fake.hold { $0.method == "PATCH" && $0.table == "notes" }
        let mark = harness.fake.restRequests.count
        #expect(harness.actions().setPinned(noteId: noteId, pinned: true))
        await held.untilArrived()
        #expect(harness.session.isSyncing)

        let retry = Task { await model.retry() }
        // The retry waits for the running drain before it resets anything: no entry goes
        // back to pending while another write is in flight.
        await harness.eventually { harness.session.isRetryingBlocked }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(harness.queue.first { $0.entityId == tagId }?.status == "blocked", "nothing reset while the pin is in flight")
        #expect(model.line == .blocked(count: 1, reason: BlockedReason.serverRefused, retry: .retrying))
        #expect(harness.count("POST", "tags", since: mark) == 0, "nothing sent beside the running drain")
        held.open()
        #expect(await retry.value == .sent(retried: 1, blockedAgain: 0))
        await harness.session.settle()

        #expect(harness.count("PATCH", "notes", since: mark) == 1, "the pin went once")
        #expect(harness.count("POST", "tags", since: mark) == 1, "the tag went once")
        #expect(harness.queue.isEmpty)
    }

    // MARK: What a retry leaves alone

    @Test func aRetryLeavesHeldEntriesOtherPendingEntriesAndNoteRowsAlone() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let inConflict = try await harness.syncedNote(title: "Fake in conflict")
        let waiting = try await harness.syncedNote(title: "Fake waiting")
        let blockedTag = try await harness.blockedTag()
        await harness.goOffline()
        try harness.putInConflict(inConflict)
        // Held for the conflict: one blocked, one pending, one link of a note deleted
        // on another device.
        try harness.insertEntry("pin", "note", inConflict, status: "blocked", retryCount: 5, lastError: "[42501] Fake")
        try harness.insertEntry("soft_delete", "note", inConflict, payload: "{\"deleted_at\":null}", retryCount: 2, lastAttemptAt: Kit.now)
        try harness.insertEntry("add_tag", "noteTag", "\(inConflict):\(blockedTag)", payload: "{}", status: "blocked", retryCount: 5, lastError: "[23503] Fake")
        // Pending, mid-delay, not held.
        try harness.insertEntry("pin", "note", waiting, retryCount: 3, lastError: "[503] Fake", lastAttemptAt: Date())
        let model = SyncStatusModel(session: harness.session)
        #expect(model.queue == SyncQueueStatus(pending: 1, blocked: 1, heldForConflict: 3, blockedError: model.queue.blockedError))

        let rowsBefore = try harness.queueRows()
        let notesBefore = try harness.noteRows()
        #expect(try harness.store.retryBlockedEntries(at: Kit.now) == 1)
        let rowsAfter = try harness.queueRows()
        #expect(rowsAfter.count == rowsBefore.count)
        for (before, after) in zip(rowsBefore, rowsAfter) {
            if before["entityId"] == blockedTag.databaseValue, before["entityType"] == "tag".databaseValue {
                #expect(after["status"] == "pending".databaseValue)
                #expect(after["retryCount"] == 0.databaseValue)
                #expect(after["payload"] == before["payload"], "the payload is never edited")
                #expect(after["clientMutationId"] == before["clientMutationId"])
            } else {
                #expect(after == before, "untouched: \(before)")
            }
        }
        #expect(try harness.noteRows() == notesBefore, "no note row changed")
    }

    // MARK: A write the server already applied

    @Test func aRetriedCreateWhoseReplyWasLostSendsNoSecondInsert() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.landWithReplyLost { $0.method == "POST" && $0.path == "/rest/v1/notes" }
        #expect(h.fake.note(noteId) != nil)
        try h.writeDirectly { try $0.execute(sql: "UPDATE syncQueue SET status = 'blocked', retryCount = 5, lastError = 'The network connection was lost.'") }

        #expect(try h.store.retryBlockedEntries(at: h.clock) == 1)
        let result = try await h.runDrain(concurrency: 1)

        #expect(result.processed == 1)
        #expect(result.conflicts == 0)
        #expect(h.fake.restRequests.filter { $0.method == "POST" && $0.table == "notes" }.count == 1, "one insert in all")
        #expect(h.fake.notes.count == 1)
        let local = try h.local(noteId)
        #expect(local.syncStatus == "synced")
        #expect(try h.store.noteConflict(noteId: noteId) == nil)
        #expect(try h.store.queueEntries().isEmpty)
    }

    @Test func aRetriedUpdateWhoseReplyWasLostRaisesNoConflict() async throws {
        let h = try await WriteHarness.make()
        let noteId = try h.createNote()
        try await h.runDrain()
        try h.edit(noteId, html: "<p>Fake edit whose reply is lost</p>")
        try await h.landWithReplyLost { $0.method == "PATCH" && $0.table == "notes" }
        let landed = try #require(h.fake.note(noteId))
        #expect(landed.contentHash == (try h.local(noteId)).contentHash)
        try h.writeDirectly { try $0.execute(sql: "UPDATE syncQueue SET status = 'blocked', retryCount = 5, lastError = 'The network connection was lost.'") }

        #expect(try h.store.retryBlockedEntries(at: h.clock) == 1)
        let result = try await h.runDrain(concurrency: 1)

        #expect(result.conflicts == 0)
        #expect(result.processed == 1)
        let local = try h.local(noteId)
        #expect(local.syncStatus == "synced")
        #expect(local.confirmedContentHash == local.contentHash)
        #expect(h.fake.note(noteId)?.contentHash == local.contentHash, "the same words; no second version")
        #expect(h.fake.notes.count == 1)
        #expect(try h.store.noteConflict(noteId: noteId) == nil)
        #expect(try h.store.queueEntries().isEmpty)
    }

    // MARK: Lock, auto-lock, sign-out mid-retry

    @Test(arguments: [false, true])
    func aLockOrSignOutMidRetrySendsNothingAfterItAndLeavesTheQueueRetryable(signOut: Bool) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        try await harness.blockedTag(named: "Fake first")
        try await harness.blockedTag(named: "Fake second")
        let model = SyncStatusModel(session: harness.session)
        let payloads = Set(harness.queue.map(\.payload))
        // Both creates go in one batch: hold both at the server.
        let held = [
            harness.fake.hold { $0.method == "POST" && $0.table == "tags" },
            harness.fake.hold { $0.method == "POST" && $0.table == "tags" },
        ]
        let session = harness.session

        let retry = Task { await model.retry() }
        for reply in held { await reply.untilArrived() }
        // Auto-lock and lock both end in the key clear `lock()` runs.
        if signOut { harness.signOut() } else { harness.lock() }
        let atLock = harness.fake.requests.count
        for reply in held { reply.open() }
        let outcome = await retry.value
        await session.settle()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(outcome == .stopped(retried: 2))
        #expect(harness.fake.requests.count == atLock, "no request after the lock")
        #expect(model.line == .hidden)
        if signOut {
            #expect(harness.files().isEmpty)
        } else {
            // Nothing half-applied: both entries are queued, pending, with their payloads.
            let reopened = try Kit.open(harness.directory)
            let entries = try reopened.queueEntries().filter { $0.entityType == "tag" }
            #expect(entries.count == 2)
            #expect(entries.allSatisfy { $0.status == "pending" })
            #expect(Set(entries.map(\.payload)) == payloads)
        }
    }

    // MARK: Fails again

    @Test func aRetryThatFailsAgainShowsTheNewCountAndReason() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        try await harness.blockedTag(named: "Fake one")
        try await harness.blockedTag(named: "Fake two")
        let model = SyncStatusModel(session: harness.session)
        await harness.eventually { model.queue.blocked == 2 }
        #expect(model.line.text == "2 changes blocked: The server refused this change. It needs attention from the app owner.")

        // This time one goes, and the other fails another way.
        harness.fake.script(.pgError(400, code: "P0001", message: "refusing plaintext Fake secret title")) { request in
            request.method == "POST" && request.table == "tags" && request.bodyObject?["name"] as? String == "Fake two"
        }
        #expect(await model.retry() == .sent(retried: 2, blockedAgain: 1))
        #expect(model.queue.blocked == 1)
        #expect(model.line.text == "1 change blocked: This note predates the encryption upgrade and needs to be re-saved.")
        #expect(model.line.offersRetry)
        #expect(!(model.line.text ?? "").contains("Fake secret"))
    }

    // MARK: Leaks

    @Test func theLineNeverShowsTheServersWordsATitleATokenOrAKey() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let secrets = ["Fake secret title", "eyJhbGciOiJIUzI1NiJ9.fake-token", "00112233445566778899aabbccddeeff"]
        try await harness.blockedTag(message: "denied for " + secrets.joined(separator: " "))
        let model = SyncStatusModel(session: harness.session)
        let recorded = try #require(harness.queue.first?.lastError)
        #expect(secrets.allSatisfy(recorded.contains), "the raw text is kept for diagnosis")
        for shown in [model.line.text, model.line.accessibilityLabel, model.line.caption, model.line.retryTitle].compactMap({ $0 }) {
            for secret in secrets { #expect(!shown.contains(secret), "\(shown)") }
        }
        #expect(model.line.text == "1 change blocked: The server refused this change. It needs attention from the app owner.")
    }

    // MARK: Never "synced"

    @Test func theLineNeverSaysSyncedWhileAnythingIsPendingBlockedOrHeld() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = try await harness.syncedNote()
        var clock = Date()
        let model = SyncStatusModel(session: harness.session, now: { clock })
        func look(_ expected: SyncStatusLine, _ counts: (pending: Int, blocked: Int, held: Int)) {
            model.refresh()
            #expect(model.line == expected)
            #expect(model.queue.pending == counts.pending && model.queue.blocked == counts.blocked && model.queue.heldForConflict == counts.held, "\(model.queue)")
            for shown in [model.line.text, model.line.accessibilityLabel].compactMap({ $0 }) {
                #expect(!shown.lowercased().contains("synced"), "\(shown)")
            }
        }

        // Blocked only.
        try await harness.blockedTag()
        look(.blocked(count: 1, reason: BlockedReason.serverRefused, retry: .available), (0, 1, 0))
        try await harness.store.queue.write { db in try db.execute(sql: "DELETE FROM syncQueue") }

        // Pending only: a pin the server answers 503, in its retry delay, then stuck.
        harness.fake.script(.pgError(503, code: "XX000", message: "Fake unavailable")) { $0.method == "PATCH" && $0.table == "notes" }
        #expect(harness.actions().setPinned(noteId: LowercaseUUID(noteId)!, pinned: true))
        await harness.session.settle()
        look(.hidden, (1, 0, 0))
        clock = clock.addingTimeInterval(30)
        look(.pending(count: 1), (1, 0, 0))

        // Held only: the same pin, now behind an open conflict. The note carries the
        // marker; the line shows nothing, and never "synced".
        try harness.putInConflict(noteId)
        look(.hidden, (0, 0, 1))
    }

    // MARK: The database is behind

    @Test func aDatabaseBehindSendsNoWriteAndTheLineSaysWhy() async throws {
        let harness = try await HostHarness()
        harness.fake.schemaVersion = 0
        await harness.unlockAndSettle()
        #expect(harness.session.databaseBehind != nil)
        // A change blocked before the server fell behind, as a past drain left it.
        try harness.insertEntry("create", "tag", SyncKit.id(), payload: "{\"name\":\"Fake\",\"color\":\"stone\"}", status: "blocked", retryCount: 5, lastError: "[42501] Fake")
        let model = SyncStatusModel(session: harness.session)
        #expect(model.line.caption == "Retry waits for the database update.")
        #expect(!model.line.offersRetry)
        let before = try harness.queueRows()
        let mark = harness.writeRequests.count
        #expect(await model.retry() == .notStarted(.databaseBehind))
        #expect(await harness.session.retryBlockedChanges() == .notStarted(.databaseBehind))
        await harness.session.settle()
        #expect(harness.writeRequests.count == mark, "no write")
        #expect(try harness.queueRows() == before)
    }
}
