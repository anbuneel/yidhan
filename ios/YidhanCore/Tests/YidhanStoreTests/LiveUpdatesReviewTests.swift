import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// PR 363, the first review round. Each test failed before its fix. Time moves only on
// the fake clock.

@MainActor
@Suite("Live updates fallback: review fixes", .serialized)
struct LiveUpdatesReviewTests {
    /// Moves the clock one second at a time until the source is asked to subscribe
    /// again, and says how many seconds that took. Nil after `limit` seconds.
    private func secondsUntilNextAttempt(_ harness: HostHarness, limit: Int = 200) async -> Int? {
        let before = harness.source.attempts
        for second in 1...limit {
            await harness.run(seconds: 1)
            if harness.source.attempts > before { return second }
        }
        return nil
    }

    // MARK: 1. Retry from a failed library runs a sync

    @Test func aRefreshAfterAFailedFirstSyncRunsOneSyncAndLoads() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote(title: "Fake title")
        // Every notes read of the first sync fails (hydration, then the sync's pull):
        // the first open shows a failure.
        for _ in 0..<2 {
            harness.fake.script(.failure(URLError(.timedOut))) { $0.method == "GET" && $0.table == "notes" && $0.value("select") == "*" }
        }
        await harness.unlockAndSettle()
        #expect(harness.session.firstSyncFinished)
        let first = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: false)
        #expect(first == .failure(.offline), "\(first)")

        // The server is back. Retry is a refresh: one sync, and the note loads.
        let runs = harness.session.fullSyncRuns
        let again = await harness.host.localLibrary(keys: Kit.key(), userId: Kit.testUser, refresh: true)
        #expect(harness.session.fullSyncRuns == runs + 1)
        #expect((try? again.get())?.map(\.id.value) == [id])
    }

    // MARK: 2. Flapping backs off

    @Test func streamsThatCloseRightAfterTheJoinBackOffToTheCap() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var waits: [Int] = []
        for _ in 0..<10 {
            #expect(harness.session.engine.isRealtimeActive)
            harness.source.end()
            await harness.until { harness.session.liveUpdatesOff }
            waits.append(await secondsUntilNextAttempt(harness) ?? -1)
            await harness.settleAll()
        }
        #expect(waits == [2, 4, 8, 16, 32, 60, 60, 60, 60, 60])
        #expect(harness.source.subscribeCount == 11)
    }

    @Test func streamsThatStayedUpStartAgainFromTheShortestWait() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        // Three quick drops push the wait up.
        for _ in 0..<3 {
            harness.source.end()
            await harness.until { harness.session.liveUpdatesOff }
            _ = await secondsUntilNextAttempt(harness)
            await harness.settleAll()
        }
        #expect(harness.session.fallback.subscribeFailures == 3)
        // These streams stay up past the stable time, then drop.
        await harness.run(seconds: 121)
        #expect(harness.session.fallback.subscribeFailures == 0)
        harness.source.end()
        await harness.until { harness.session.liveUpdatesOff }
        #expect(await secondsUntilNextAttempt(harness) == 2)
    }

    // MARK: 3. An end while the subscribe returns is not a success

    @Test func anEndBeforeTheStreamsAreStoredIsAnEnd() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.source.failSubscribe = false
        // The retry's subscribe joins, and a channel closes before it returns.
        let source = harness.source
        source.beforeReturning = { [weak source] in
            source?.beforeReturning = nil
            source?.end()
        }
        await harness.run(seconds: 2)
        await harness.until { harness.session.fallback.subscribeRetryWaiting }

        #expect(harness.session.subscribeRetries == 1)
        #expect(!harness.session.engine.isRealtimeActive)
        #expect(!harness.source.isOpen)
        #expect(harness.session.liveUpdatesOff, "realtime is off, so the flag says so")
        #expect(harness.session.fallback.subscribeRetryWaiting, "and a retry waits")

        // The next retry opens streams that stay.
        _ = await secondsUntilNextAttempt(harness)
        await harness.settleAll()
        #expect(harness.session.engine.isRealtimeActive)
        #expect(!harness.session.liveUpdatesOff)
    }

    @Test func anEndRightAfterTheStreamsAreStoredIsAnEnd() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.source.failSubscribe = false
        let source = harness.source
        let engine = harness.session.engine
        engine.afterRealtimeStored = { [weak source, weak engine] in
            engine?.afterRealtimeStored = nil
            source?.end()
        }
        await harness.run(seconds: 2)
        await harness.until { harness.session.fallback.subscribeRetryWaiting }

        #expect(harness.session.subscribeRetries == 1)
        #expect(!harness.session.engine.isRealtimeActive)
        #expect(harness.session.liveUpdatesOff)
        #expect(harness.session.fallback.subscribeRetryWaiting)
        #expect(harness.session.fallback.subscribeFailures == 2, "the failed subscribe, then the early end: one each")

        _ = await secondsUntilNextAttempt(harness)
        await harness.settleAll()
        #expect(harness.session.engine.isRealtimeActive)
        #expect(!harness.session.liveUpdatesOff)
    }

    // MARK: 4. Streams that come back pull what was missed

    @Test func aRetryThatWorksPullsOnceWhatWasSentWhileTheStreamsWereDown() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        harness.source.failSubscribe = true
        harness.source.end()
        await harness.until { harness.session.liveUpdatesOff }
        // Another device saves a note while the streams are down; no event comes.
        let id = try harness.serverNote(title: "Fake missed title")

        // Two retries fail: no sync for them.
        await harness.run(seconds: 6)
        #expect(harness.source.attempts == 3)
        #expect(harness.session.fullSyncRuns == runs)

        // The third works: one full sync, before any timed pull.
        harness.source.failSubscribe = false
        await harness.run(seconds: 8)
        #expect(!harness.session.liveUpdatesOff)
        #expect(harness.session.timedPullRuns == 0)
        #expect(harness.session.fullSyncRuns == runs + 1)
        #expect(try harness.store.note(id: LowercaseUUID(id)!) != nil)
    }

    // MARK: 5. A database behind does not turn realtime off for good

    @Test func aRetryThatMeetsADatabaseBehindStartsAgainOnceItCatchesUp() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.source.failSubscribe = false
        let attempts = harness.source.attempts
        // The retry fires, and the database is found behind before its subscribe runs.
        harness.clock.advance(by: .seconds(2))
        #expect(harness.session.subscribeRetries == 1)
        harness.session.schemaGate.update(.databaseBehind(appliedVersion: 0, requiredVersion: SchemaGuard.requiredVersion))
        await harness.session.fallback.retryTask?.value
        #expect(harness.source.attempts == attempts, "no subscribe while the database is behind")

        // "Check again": the database is current. The sync that says so subscribes.
        harness.session.requestFullSync()
        await harness.settleAll()
        #expect(harness.session.databaseBehind == nil)
        #expect(harness.session.engine.isRealtimeActive)
        #expect(!harness.session.liveUpdatesOff)
    }

    // MARK: 6. Closing the faded view during a pull

    @Test func closingTheFadedViewDuringAPullKeepsItsNotesOutOfMemory() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote(title: "Fake trashed title")
        let actions = harness.actions(now: Date())
        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        await harness.settleAll()
        actions.loadFaded()
        #expect(try actions.loadedFaded().count == 1)

        let held = harness.fake.hold { $0.method == "GET" && $0.table == "notes" && $0.value("select") == "*" }
        let refresh = Task { await actions.refreshFaded() }
        await held.untilArrived()
        // The reader taps Done while the pull runs.
        actions.closeFaded()
        held.open()
        await refresh.value
        #expect(actions.faded == .idle, "nothing was read back")

        // A later store change does not read the trash either.
        actions.storeChanged()
        #expect(actions.faded == .idle)
    }

    @Test func aPullInTheOpenFadedViewReadsTheTrashAgain() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions(now: Date())
        actions.loadFaded()
        #expect(try actions.loadedFaded().isEmpty)
        let id = try harness.serverNote(title: "Fake trashed elsewhere")
        await harness.session.syncAndWait()
        var row = try #require(harness.fake.note(id))
        row.deletedAt = harness.fake.nextStamp()
        row.updatedAt = harness.fake.nextStamp()
        harness.fake.put(row)
        await actions.refreshFaded()
        #expect(try actions.loadedFaded().map(\.id.value) == [id])
    }
}
