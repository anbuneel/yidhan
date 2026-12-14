import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore

// The order of realtime starts, stops and end reports when they overlap. A start, a
// stop or an end report takes a generation and a place on the serial chain. If those
// are two steps, a call held between them queues behind a later call, and its work
// then closes the later call's streams. The fake source shares its channels by name,
// as the real one does, so a late cancel closes the newer stream. Every id is fake.

@Suite("Realtime: order of overlapping calls")
struct RealtimeOrderTests {
    // Seen once in a full run on 2026-12-14 as a failure of
    // `twoOverlappingStartsLeaveOneOpenSubscription`. This forces that order.
    @Test func anEarlierStartHeldAfterItsNumberDoesNotCloseALaterStart() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        let server = try h.server()
        let gate = NumberedGate(.start)
        engine.afterRealtimeNumbered = gate.hook

        let first = Task { try await engine.startRealtime(source: source, links: server) }
        await gate.untilReached()
        let second = try await engine.startRealtime(source: source, links: server)
        gate.open()
        let earlier = try await first.value
        await engine.realtimeSettled()

        #expect(second > earlier)
        #expect(source.isOpen)
        #expect(engine.isRealtimeActive)
        #expect(engine.isRealtimeOpen(second))
        source.send(try h.upsertEvent(h.serverNote()))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
    }

    // A stop between two starts: the stop's cancel must run before the second start
    // opens its streams, not after.
    @Test func aStopHeldAfterItsNumberDoesNotCloseTheStartAfterIt() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        let gate = NumberedGate(.stop)
        engine.afterRealtimeNumbered = gate.hook

        let stopped = offThread { engine.stopRealtime() }
        await gate.untilReached()
        let generation = try await engine.startRealtime(source: source, links: try h.server())
        gate.open()
        await stopped.value
        await engine.realtimeSettled()

        #expect(source.isOpen)
        #expect(engine.isRealtimeActive)
        #expect(engine.isRealtimeOpen(generation))
        source.send(try h.upsertEvent(h.serverNote()))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
    }

    // The server closes the streams, and the session starts new ones before the end
    // report has queued its cancel of the old handle.
    @Test func anEndReportHeldAfterItsNumberDoesNotCloseTheStartAfterIt() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, log) = try await h.realtimeEngine()
        let ended = EndedLog()
        engine.observeRealtimeEnded { ended.add($0) }
        let gate = NumberedGate(.ended)
        engine.afterRealtimeNumbered = gate.hook

        let reported = offThread { source.end() }
        await gate.untilReached()
        let generation = try await engine.startRealtime(source: source, links: try h.server())
        gate.open()
        await reported.value
        await engine.realtimeSettled()

        #expect(ended.generations == [1])
        #expect(source.isOpen)
        #expect(engine.isRealtimeActive)
        #expect(engine.isRealtimeOpen(generation))
        source.send(try h.upsertEvent(h.serverNote()))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied)])
    }

    // A start, a stop and a start called at once from three tasks, many times. Whatever
    // order they land in, the engine and the source agree: open streams are the current
    // ones, and no streams means the engine says so.
    @Test func aStartAStopAndAStartAtOnceLeaveTheEngineAndTheSourceAgreeing() async throws {
        let h = try await WriteHarness.make()
        let (engine, source, _) = try await h.realtimeEngine()
        source.cancelDelay = .milliseconds(2)
        let server = try h.server()
        for round in 0..<25 {
            async let first: Int? = try? engine.startRealtime(source: source, links: server)
            async let stop: Void = offThread { engine.stopRealtime() }.value
            async let second: Int? = try? engine.startRealtime(source: source, links: server)
            _ = await (first, stop, second)
            await engine.realtimeSettled()
            #expect(source.isOpen == engine.isRealtimeActive, "round \(round)")
        }
        // Whatever the last round left, a start now opens one subscription that works.
        let generation = try await engine.startRealtime(source: source, links: server)
        await engine.realtimeSettled()
        #expect(source.isOpen)
        #expect(engine.isRealtimeOpen(generation))
    }
}

/// Holds the first realtime call of one kind right after it took its generation, until
/// the test lets it go. It blocks that call's thread, as a slow scheduler would.
final class NumberedGate: @unchecked Sendable {
    private let step: RealtimeStep
    private let lock = NSLock()
    private var used = false
    private var reached = false
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private let release = DispatchSemaphore(value: 0)

    init(_ step: RealtimeStep) { self.step = step }

    var hook: @Sendable (RealtimeStep) -> Void {
        { [self] in pass($0) }
    }

    private func pass(_ called: RealtimeStep) {
        let arriving: [CheckedContinuation<Void, Never>]? = lock.withLock {
            guard called == step, !used else { return nil }
            used = true
            reached = true
            defer { arrivals = [] }
            return arrivals
        }
        guard let arriving else { return }
        arriving.forEach { $0.resume() }
        // A timeout, so a broken test fails instead of hanging the run.
        _ = release.wait(timeout: .now() + 5)
    }

    func untilReached() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if reached { return true }
                arrivals.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    func open() { release.signal() }
}

final class EndedLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Int] = []
    func add(_ generation: Int) { lock.withLock { items.append(generation) } }
    var generations: [Int] { lock.withLock { items } }
}

/// Runs `body` on a plain thread, not the test's task, so a gate can block it.
private func offThread(_ body: @escaping @Sendable () -> Void) -> Task<Void, Never> {
    Task {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                body()
                continuation.resume()
            }
        }
    }
}
