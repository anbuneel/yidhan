import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// PR 363, the second review round: which streams an end report is about, and the
// stable timer across an inactive spell. Each test failed before its fix. Time moves
// only on the fake clock.
//
// The engine tells the session about an end through a hop to the main actor, so the
// report can arrive late. These tests call `realtimeEnded(streams:)` themselves with an
// old generation: that is the late hop landing.

@MainActor
@Suite("Live updates fallback: which streams", .serialized)
struct LiveUpdatesStreamsTests {
    // MARK: A late end report

    @Test func aLateEndReportWhileANewerSubscribeIsOnItsWayIsDropped() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let session = harness.session
        let old = try #require(session.fallback.openStreams)

        // The foreground's sync subscribes again, and that subscribe is held.
        let hold = SubscribeHold()
        harness.source.subscribeHold = hold
        harness.host.appEnteredBackground()
        harness.host.appBecameActive()
        await hold.untilArrived()
        #expect(harness.source.attempts == 2)

        // The old streams' end report lands now.
        session.realtimeEnded(streams: old)
        hold.open()
        await harness.settleAll()

        #expect(session.engine.isRealtimeActive)
        #expect(!session.liveUpdatesOff, "the new streams are marked on")
        #expect(!session.fallback.subscribeRetryWaiting)
        #expect(session.fallback.subscribeFailures == 0, "the old end was not counted")
        #expect(harness.clock.waiting.contains(.seconds(120)), "the new streams' stable timer runs")

        // The new streams' own end is still seen, and retried.
        harness.source.end()
        await harness.until { session.liveUpdatesOff }
        #expect(session.fallback.subscribeRetryWaiting)
        #expect(await harness.secondsUntilNextAttempt() == 2)
        await harness.settleAll()
        #expect(session.engine.isRealtimeActive)
        #expect(!session.liveUpdatesOff)
    }

    @Test func aLateEndReportAfterANewerSubscribeWorkedLeavesItsStreamsAlone() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let session = harness.session
        let old = try #require(session.fallback.openStreams)

        // The foreground replaces the streams, and the new subscribe works.
        harness.host.appEnteredBackground()
        harness.host.appBecameActive()
        await harness.settleAll()
        let new = try #require(session.fallback.openStreams)
        #expect(new != old)
        #expect(harness.clock.waiting == [.seconds(60), .seconds(120)])
        let runs = session.fullSyncRuns

        // The old streams' end report lands now.
        session.realtimeEnded(streams: old)
        await harness.settleAll()

        #expect(session.engine.isRealtimeActive)
        #expect(harness.source.isOpen)
        #expect(!session.liveUpdatesOff, "the healthy streams stay marked on")
        #expect(session.fallback.subscribeFailures == 0)
        #expect(harness.clock.waiting == [.seconds(60), .seconds(120)], "no retry, and the stable timer still runs")
        await harness.run(seconds: 30)
        #expect(harness.source.attempts == 2, "no needless subscribe")
        #expect(session.fullSyncRuns == runs, "and no catch-up sync")

        // The new streams' own end is still seen, and retried.
        harness.source.end()
        await harness.until { session.liveUpdatesOff }
        #expect(session.fallback.subscribeRetryWaiting)
        #expect(await harness.secondsUntilNextAttempt() == 2)
        await harness.settleAll()
        #expect(session.engine.isRealtimeActive)
        #expect(!session.liveUpdatesOff)
    }

    // MARK: The stable timer runs only while active

    @Test func theFailureCountResetsAfterTheStableTimeOfActiveTimeAcrossAnInactiveSpell() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let session = harness.session
        // Two quick drops push the count up; the second retry opens streams that stay.
        for _ in 0..<2 {
            harness.source.end()
            await harness.until { session.liveUpdatesOff }
            _ = await harness.secondsUntilNextAttempt()
            await harness.settleAll()
        }
        #expect(session.engine.isRealtimeActive)
        #expect(session.fallback.subscribeFailures == 2)
        let subscribes = harness.source.subscribeCount
        await harness.run(seconds: 60)
        #expect(session.fallback.subscribeFailures == 2)

        // The database is found behind. The streams stay open; nothing may run.
        harness.fake.schemaVersion = 0
        session.schemaGate.update(.databaseBehind(appliedVersion: 0, requiredVersion: SchemaGuard.requiredVersion))
        session.requestFullSync()
        await harness.settleAll()
        #expect(session.databaseBehind != nil)
        #expect(harness.source.isOpen)
        #expect(harness.clock.waiting.isEmpty, "no timer while inactive, the stable one included")
        await harness.run(seconds: 300)
        #expect(session.fallback.subscribeFailures == 2, "inactive time does not count")

        // The database catches up. The same streams are still open.
        harness.fake.schemaVersion = 1
        session.requestFullSync()
        await harness.settleAll()
        #expect(session.databaseBehind == nil)
        #expect(harness.source.subscribeCount == subscribes, "the same streams")
        #expect(harness.clock.waiting.contains(.seconds(120)), "the stable timer starts again")
        await harness.run(seconds: 119)
        #expect(session.fallback.subscribeFailures == 2)
        await harness.run(seconds: 1)
        #expect(session.fallback.subscribeFailures == 0, "reset after the stable time of active time")
    }
}
