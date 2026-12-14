import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore

// Shared by the live-updates fallback tests (the timed pull and the subscribe retry).
// Time moves only when a test moves `FakeSyncClock`: no test sleeps for the interval.

/// A clock that moves only when the test says so. Timers fire in due order, one at a
/// time, with `now` at each one's due time.
@MainActor
final class FakeSyncClock: SyncClock {
    private(set) var now: Duration = .zero
    /// Every timer ever set, cancelled ones too.
    private(set) var scheduled = 0
    private var timers: [FakeTimer] = []

    final class FakeTimer: SyncClockTimer {
        let due: Duration
        let order: Int
        let body: @MainActor () -> Void
        private(set) var cancelled = false
        init(due: Duration, order: Int, body: @escaping @MainActor () -> Void) {
            self.due = due
            self.order = order
            self.body = body
        }
        func cancel() { cancelled = true }
    }

    func after(_ delay: Duration, _ body: @escaping @MainActor () -> Void) -> any SyncClockTimer {
        scheduled += 1
        let timer = FakeTimer(due: now + delay, order: scheduled, body: body)
        timers.append(timer)
        return timer
    }

    /// How long each live timer still has to wait, shortest first.
    var waiting: [Duration] {
        timers.filter { !$0.cancelled }.map { $0.due - now }.sorted()
    }

    func advance(by delay: Duration) {
        let end = now + delay
        while let next = timers.filter({ !$0.cancelled && $0.due <= end }).min(by: { ($0.due, $0.order) < ($1.due, $1.order) }) {
            timers.removeAll { $0 === next }
            now = next.due
            next.body()
        }
        now = end
        timers.removeAll { $0.cancelled }
    }
}

extension HostHarness {
    /// Moves the clock one second at a time. After each second, every sync and subscribe
    /// it started finishes before the next. `each` runs after each second.
    func run(seconds: Int, each: () -> Void = {}) async {
        for _ in 0..<seconds {
            clock.advance(by: .seconds(1))
            await settleAll()
            each()
        }
    }

    /// Waits for the session's sync, its subscribe retry, realtime and the engine queue.
    func settleAll() async {
        guard let session = host.session else { return }
        for _ in 0..<3 {
            await session.fallback.retryTask?.value
            await session.settle()
            await session.engine.realtimeSettled()
            await session.engine.settle()
            await Task.yield()
        }
    }

    /// The seconds since the start of the clock at which the source was asked to
    /// subscribe, over `seconds` seconds.
    func subscribeTimes(over seconds: Int) async -> [Int] {
        var times: [Int] = []
        var seen = source.attempts
        await run(seconds: seconds) {
            let attempts = source.attempts
            if attempts > seen {
                times += Array(repeating: Int(clock.now.components.seconds), count: attempts - seen)
                seen = attempts
            }
        }
        return times
    }

    /// Runs the clock until the source is asked to subscribe again. The seconds it took,
    /// or nil after `limit`.
    func secondsUntilNextAttempt(limit: Int = 200) async -> Int? {
        let before = source.attempts
        for second in 1...limit {
            await run(seconds: 1)
            if source.attempts > before { return second }
        }
        return nil
    }
}
