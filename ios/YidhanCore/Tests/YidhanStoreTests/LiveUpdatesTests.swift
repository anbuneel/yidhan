import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The timed pull and the subscribe retry, where they should fire. Time moves only on
// the fake clock.

@MainActor
@Suite("Live updates fallback", .serialized)
struct LiveUpdatesTests {
    @Test func theTimedPullBringsInAnotherDevicesNoteEverySixtySeconds() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let runs = harness.session.fullSyncRuns
        #expect(harness.clock.waiting == [.seconds(60), .seconds(120)], "the timed pull, and the streams' stable time")
        // A note another device wrote, whose realtime event never came.
        let id = try harness.serverNote(title: "Fake missed title", html: "<p>Fake missed words</p>")

        await harness.run(seconds: 59)
        #expect(try harness.store.note(id: LowercaseUUID(id)!) == nil, "not before the interval")
        await harness.run(seconds: 1)
        #expect(try harness.store.note(id: LowercaseUUID(id)!) != nil)
        #expect(harness.session.timedPullRuns == 1)
        #expect(harness.session.fullSyncRuns == runs + 1)

        await harness.run(seconds: 120)
        #expect(harness.session.timedPullRuns == 3)
        #expect(harness.writeRequests.isEmpty, "a pull with nothing queued writes nothing")
    }

    @Test func aFailedSubscribeSetsTheFlagAndTheRetryClearsIt() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        #expect(harness.session.liveUpdatesOff)
        #expect(!harness.session.engine.isRealtimeActive)

        harness.source.failSubscribe = false
        await harness.run(seconds: 2)
        #expect(harness.session.subscribeRetries == 1)
        #expect(!harness.session.liveUpdatesOff)
        #expect(harness.session.engine.isRealtimeActive)
        #expect(harness.source.attempts == 2 && harness.source.subscribeCount == 1)
        #expect(harness.clock.waiting == [.seconds(58), .seconds(120)], "only the timed pull and the stable time wait")
    }

    @Test func aStreamTheServerClosesIsOpenedAgain() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        #expect(harness.session.engine.isRealtimeActive)
        #expect(!harness.session.liveUpdatesOff)

        harness.source.end()
        await harness.until { harness.session.liveUpdatesOff }
        #expect(harness.session.liveUpdatesOff)
        #expect(!harness.session.engine.isRealtimeActive)

        await harness.run(seconds: 2)
        #expect(harness.session.subscribeRetries == 1)
        #expect(harness.source.subscribeCount == 2)
        #expect(harness.source.isOpen)
        #expect(!harness.session.liveUpdatesOff)

        // Events arrive again.
        let id = try harness.serverNote()
        harness.source.send(try harness.write.upsertEvent(id))
        await harness.settleAll()
        #expect(try harness.store.note(id: LowercaseUUID(id)!) != nil)
    }

    @Test func aClosedStreamWhileTheServerStaysDownBacksOffThenRecovers() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.source.failSubscribe = true
        harness.source.end()
        await harness.until { harness.session.liveUpdatesOff }
        let times = await harness.subscribeTimes(over: 30)
        #expect(times == [2, 6, 14, 30])

        harness.source.failSubscribe = false
        await harness.run(seconds: 32)
        #expect(!harness.session.liveUpdatesOff)
        #expect(harness.source.isOpen)
    }

    @Test func theTimersStopInTheBackgroundAndStartAgainInTheForeground() async throws {
        let harness = try await HostHarness()
        harness.source.failSubscribe = true
        await harness.unlockAndSettle()
        harness.host.appEnteredBackground()
        #expect(harness.clock.waiting.isEmpty)
        harness.source.failSubscribe = false
        harness.host.appBecameActive()
        await harness.settleAll()
        // The foreground's own sync subscribed; no retry waits.
        #expect(!harness.session.liveUpdatesOff)
        #expect(harness.clock.waiting == [.seconds(60), .seconds(120)])
    }

    @Test func theNetworkComingBackStartsTheTimersAgain() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.reachability.report(false)
        await harness.until { harness.session.networkOffline }
        #expect(harness.clock.waiting.isEmpty)
        harness.reachability.report(true)
        await harness.until { !harness.session.networkOffline }
        await harness.settleAll()
        #expect(harness.clock.waiting == [.seconds(60), .seconds(120)])
    }

    @Test func theRetryWaitsDoubleUpToTheCap() {
        let policy = LiveUpdatesPolicy.standard
        let waits = (1...8).map { policy.subscribeDelay(afterFailures: $0) }
        #expect(waits == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(32), .seconds(60), .seconds(60), .seconds(60)])
        #expect(policy.subscribeDelay(afterFailures: 0) == .seconds(2))
        #expect(policy.subscribeDelay(afterFailures: 10_000) == .seconds(60))
        #expect(policy.pullInterval == .seconds(60))
    }
}
