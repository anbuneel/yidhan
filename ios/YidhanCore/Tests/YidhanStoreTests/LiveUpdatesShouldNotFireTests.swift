import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The timed pull and the subscribe retry, where they must NOT fire. Written before the
// cases where they should (CLAUDE.md, "Test where the feature should not fire"). Time
// moves only on the fake clock; no test waits out the real interval.

@MainActor
@Suite("Live updates fallback: where it should not fire", .serialized)
struct LiveUpdatesShouldNotFireTests {
    // MARK: Another account

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test(arguments: [TestAccountSetting.none.withSwitchOff, TestAccountSetting(userId: Kit.otherUser).withSwitchOff])
    func switchOffAnotherAccountGetsNoTimerNoRetryAndNoRequest(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.source.failSubscribe = true
        harness.fake.clearLog()
        #expect(!harness.unlock())
        harness.host.appBecameActive()
        harness.reachability.report(false)
        harness.reachability.report(true)
        await harness.run(seconds: 600)

        #expect(harness.host.session == nil)
        #expect(harness.clock.scheduled == 0, "no timer was ever set")
        #expect(harness.source.attempts == 0, "no subscribe")
        #expect(harness.fake.restRequests.isEmpty, "no request at all")
    }

    // MARK: Lock, sign-out, background, offline, stopped, behind

    @Test func aLockWhileARetryWaitsRunsNothingAfterIt() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        let session = harness.session
        #expect(session.liveUpdatesOff)
        #expect(harness.clock.waiting == [.seconds(2), .seconds(60)], "a retry and the timed pull wait")

        harness.lock()
        let sent = harness.fake.requests.count
        let attempts = harness.source.attempts
        #expect(harness.clock.waiting.isEmpty)
        await harness.run(seconds: 600)

        #expect(harness.fake.requests.count == sent, "no request after the lock")
        #expect(harness.source.attempts == attempts, "no subscribe after the lock")
        #expect(session.timedPullRuns == 0 && session.subscribeRetries == 0)
    }

    @Test func aSignOutWhileARetryWaitsRunsNothingAfterIt() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        let session = harness.session
        harness.signOut()
        let sent = harness.fake.requests.count
        let attempts = harness.source.attempts
        #expect(harness.clock.waiting.isEmpty)
        await harness.run(seconds: 600)

        #expect(harness.fake.requests.count == sent)
        #expect(harness.source.attempts == attempts)
        #expect(session.timedPullRuns == 0 && session.subscribeRetries == 0)
        #expect(harness.files().isEmpty)
    }

    @Test func aRetryAlreadyFiredIsNotAppliedAfterALock() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        let session = harness.session
        // The retry fires and its subscribe is held at the source.
        harness.source.failSubscribe = false
        let hold = SubscribeHold()
        harness.source.subscribeHold = hold
        harness.clock.advance(by: .seconds(2))
        #expect(session.subscribeRetries == 1)
        await hold.untilArrived()
        #expect(harness.source.attempts == 2, "the retry's subscribe is in flight")

        // The vault locks while it is on its way; then the join answers.
        harness.lock()
        hold.open()
        await session.fallback.retryTask?.value
        await session.engine.realtimeSettled()

        #expect(harness.source.subscribeCount == 1, "the join answered after the lock")
        #expect(harness.source.cancelCount == 1, "and its streams were closed")
        #expect(!harness.source.isOpen)
        #expect(!session.engine.isRealtimeActive)
        #expect(harness.clock.waiting.isEmpty)
    }

    @Test func theBackgroundRunsNoTimedPullAndNoRetry() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.host.appEnteredBackground()
        await harness.settleAll()
        let sent = harness.fake.requests.count
        let attempts = harness.source.attempts
        #expect(harness.clock.waiting.isEmpty)
        await harness.run(seconds: 600)

        #expect(harness.fake.requests.count == sent)
        #expect(harness.source.attempts == attempts)
        #expect(harness.session.timedPullRuns == 0 && harness.session.subscribeRetries == 0)
    }

    @Test func offlineRunsNoTimedPullAndNoRetry() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.reachability.report(false)
        await harness.until { harness.session.networkOffline }
        let sent = harness.fake.requests.count
        let attempts = harness.source.attempts
        #expect(harness.clock.waiting.isEmpty)
        await harness.run(seconds: 600)

        #expect(harness.fake.requests.count == sent)
        #expect(harness.source.attempts == attempts)
        #expect(harness.session.timedPullRuns == 0 && harness.session.subscribeRetries == 0)
    }

    @Test func aStoppedSyncRunsNoTimedPullAndNoRetry() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.session.stopSync()
        let sent = harness.fake.requests.count
        let attempts = harness.source.attempts
        #expect(harness.clock.waiting.isEmpty)
        await harness.run(seconds: 600)

        #expect(harness.fake.requests.count == sent)
        #expect(harness.source.attempts == attempts)
        #expect(harness.session.timedPullRuns == 0)
    }

    @Test func aDatabaseBehindRunsNoTimedPullAndNoRetry() async throws {
        let harness = try await HostHarness()
        harness.fake.schemaVersion = 0
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        #expect(harness.session.databaseBehind != nil)
        let sent = harness.fake.requests.count
        #expect(harness.clock.waiting.isEmpty)
        await harness.run(seconds: 600)

        #expect(harness.fake.requests.count == sent, "not even a schema read")
        #expect(harness.source.attempts == 0, "realtime never starts on a database behind")
        #expect(harness.session.timedPullRuns == 0)
    }

    @Test func aRefusedSessionIsNotRetried() async throws {
        let harness = try await HostHarness()
        harness.source.subscribeError = SyncFailure.sessionEnded
        await harness.unlockAndSettle()
        #expect(harness.refusals == 1)
        #expect(harness.session.liveUpdatesOff)
        #expect(harness.clock.waiting == [.seconds(60)], "only the timed pull waits")
        await harness.run(seconds: 300)
        #expect(harness.source.attempts == 1, "no subscribe retry")
        #expect(harness.session.subscribeRetries == 0)
    }

    // MARK: One subscription

    @Test func aForegroundWithARetryDueSubscribesOnce() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        #expect(harness.clock.waiting.first == .seconds(2))
        harness.source.failSubscribe = false
        // The return to the foreground and the retry's due time come together.
        harness.host.appBecameActive()
        harness.clock.advance(by: .seconds(2))
        await harness.settleAll()

        #expect(harness.source.attempts == 2, "the failed one, then one more")
        #expect(harness.source.subscribeCount == 1)
        #expect(harness.source.cancelCount == 0, "no second subscription replaced the first")
        #expect(harness.session.engine.isRealtimeActive)
        #expect(!harness.session.liveUpdatesOff)
    }

    @Test func aForegroundWhileARetrySubscribesDoesNotSubscribeAgain() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.source.failSubscribe = false
        let hold = SubscribeHold()
        harness.source.subscribeHold = hold
        harness.clock.advance(by: .seconds(2))
        #expect(harness.session.subscribeRetries == 1)
        await hold.untilArrived()
        // The retry's subscribe is held; the app comes back to the foreground, and its
        // sync ends while the subscribe still waits.
        harness.host.appBecameActive()
        await harness.session.settle()
        #expect(harness.source.attempts == 2, "the foreground's sync did not subscribe again")
        hold.open()
        await harness.settleAll()

        #expect(harness.source.attempts == 2)
        #expect(harness.source.subscribeCount == 1)
        #expect(harness.source.cancelCount == 0)
        #expect(!harness.session.liveUpdatesOff)
    }

    @Test func anEndReportedForReplacedOrStoppedStreamsIsIgnored() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        // The foreground replaces the first streams with new ones.
        harness.host.appEnteredBackground()
        harness.host.appBecameActive()
        await harness.settleAll()
        #expect(harness.source.subscribeCount == 2)

        harness.source.endLate(0)
        await harness.settleAll()
        #expect(!harness.session.liveUpdatesOff)
        #expect(harness.session.engine.isRealtimeActive)
        #expect(harness.source.isOpen)
        #expect(harness.clock.waiting == [.seconds(60), .seconds(120)], "no retry was set")

        // After a lock, the current streams' end is ignored too.
        let session = harness.session
        harness.lock()
        harness.source.endLate(1)
        await harness.settleAll()
        #expect(!session.liveUpdatesOff)
        #expect(harness.clock.waiting.isEmpty)
        await harness.run(seconds: 120)
        #expect(harness.source.attempts == 2)
    }

    // MARK: No storm

    @Test func aSubscribeThatKeepsFailingBacksOffToTheCap() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        #expect(harness.source.attempts == 1)
        let times = await harness.subscribeTimes(over: 600)

        // 2, 4, 8, 16, 32 seconds, then every 60. The timed pulls in between do not
        // subscribe.
        #expect(times == [2, 6, 14, 30, 62, 122, 182, 242, 302, 362, 422, 482, 542])
        #expect(harness.session.subscribeRetries == 13)
        #expect(harness.session.timedPullRuns == 10)
        #expect(harness.session.liveUpdatesOff)
    }

    // MARK: The timed pull and running syncs

    @Test func aTimedPullWhileAPushRunsIsSkippedAndNothingIsSentTwice() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let fullRuns = harness.session.fullSyncRuns
        let held = harness.fake.hold { $0.method == "POST" && $0.table == "notes" }
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake words", editor)
        saver.flush(.debounce)
        await held.untilArrived()

        harness.clock.advance(by: .seconds(60))
        #expect(harness.session.timedPullRuns == 0, "skipped while the push runs")
        held.open()
        await harness.settleAll()
        #expect(harness.session.fullSyncRuns == fullRuns)

        await harness.run(seconds: 60)
        #expect(harness.session.timedPullRuns == 1)
        #expect(harness.session.fullSyncRuns == fullRuns + 1)
        let posts = harness.fake.restRequests.filter { $0.method == "POST" && $0.table == "notes" }
        #expect(posts.count == 1, "the note was sent once")
    }

    @Test func aTimedPullWhileAFullSyncRunsIsSkipped() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let fullRuns = harness.session.fullSyncRuns
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" && $0.value("select") == "*" }
        harness.host.appBecameActive()
        await held.untilArrived()
        harness.clock.advance(by: .seconds(60))
        held.open()
        await harness.settleAll()

        #expect(harness.session.timedPullRuns == 0)
        #expect(harness.session.fullSyncRuns == fullRuns + 1, "one sync, the foreground's")
    }

    // MARK: The queue and unsynced work

    @Test func aTimedPullLeavesTheQueueAndUnsyncedWorkAlone() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        // A note whose first send failed: it waits in its retry delay.
        harness.fake.script(.failure(URLError(.timedOut))) { $0.method == "GET" && $0.table == "notes" }
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake waiting words", editor)
        saver.flush(.debounce)
        await harness.session.settle()
        let queueBefore = try harness.store.queueEntries()
        #expect(queueBefore.count == 1 && queueBefore.first?.lastAttemptAt != nil)
        let pendingId = try #require(LowercaseUUID(queueBefore[0].entityId))
        let pendingBefore = try #require(try harness.store.note(id: pendingId))
        // Another device writes a note.
        let otherId = try harness.serverNote(title: "Fake other title", html: "<p>Fake other words</p>")

        await harness.run(seconds: 60)

        #expect(harness.session.timedPullRuns == 1)
        #expect(try harness.store.note(id: LowercaseUUID(otherId)!) != nil, "the pull brought it in")
        #expect(try harness.store.queueEntries() == queueBefore, "no retry count moved, nothing queued")
        #expect(try harness.store.note(id: pendingId) == pendingBefore, "the unsynced note is as it was")
        #expect(!harness.writeRequests.contains { $0.method == "POST" }, "the waiting note was not sent early")
    }

    @Test func aTimedPullNeverReplacesUnsavedWordsOrAnOpenConflict() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title", html: "<p>Fake start</p>")
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        let (saver, editor, _) = try harness.editor(noteId)
        Kit.typeAtEnd(" fake mine", editor)
        #expect(saver.holdsUnsavedWords)

        // Another device edits the note; the timed pull brings it in.
        try harness.write.otherDeviceWrites(id, title: "Fake title", html: "<p>Fake theirs</p>")
        await harness.run(seconds: 60)
        #expect(harness.session.timedPullRuns == 1)
        #expect(NoteHTMLSerializer.serializeForSave(editor.document) == "<p>Fake start fake mine</p>", "the words on screen stay")

        // Saving keeps both: a conflict.
        #expect(saver.flush(.debounce))
        await harness.settleAll()
        let conflicted = try #require(try harness.store.note(id: noteId))
        #expect(conflicted.syncStatus == "conflict")
        let record = try #require(try harness.store.noteConflict(noteId: id))

        // With the conflict open, another device writes again and the next pull runs.
        try harness.write.otherDeviceWrites(id, title: "Fake title", html: "<p>Fake theirs again</p>")
        await harness.run(seconds: 60)
        #expect(harness.session.timedPullRuns == 2)
        #expect(try harness.store.note(id: noteId) == conflicted, "the conflicted note is not touched")
        #expect(try harness.store.noteConflict(noteId: id) == record)
        #expect(try Kit.decrypt(conflicted, key: Kit.key()).content == "<p>Fake start fake mine</p>")
        #expect(!harness.writeRequests.contains { $0.method == "PATCH" })
    }

    // MARK: Pull to refresh

    @Test func twoPullsToRefreshAtOnceRunOneSync() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" && $0.value("select") == "*" }
        async let first = harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        await held.untilArrived()
        async let second = harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        held.open()
        _ = await (first, second)

        #expect(harness.session.fullSyncRuns == runs + 1)
    }

    @Test func aPullToRefreshDuringATimedPullWaitsForItAndStartsNoSecond() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" && $0.value("select") == "*" }
        harness.clock.advance(by: .seconds(60))
        #expect(harness.session.timedPullRuns == 1)
        await held.untilArrived()
        let finished = Counter()
        let refresh = Task {
            _ = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
            finished.add()
        }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(finished.value == 0, "the refresh waits for the running sync")
        held.open()
        await refresh.value

        #expect(finished.value == 1)
        #expect(harness.session.fullSyncRuns == runs + 1)
    }
}
