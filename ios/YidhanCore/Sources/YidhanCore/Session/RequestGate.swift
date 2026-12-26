import Foundation

/// The one gate before every request to the server (`client-contract.md`, "The first
/// contact with the server").
///
/// It is open, and costs nothing, except after an unlock from the copy of the key records:
/// then the session first asks the server whether those records still hold. The gateway
/// takes each request through it. Only the token calls, the read of the account and the
/// server sign-out go around it: the question itself needs the first two.
public final class RequestGate: @unchecked Sendable {
    private let lock = NSLock()
    /// The unlock nobody has asked the server about yet, by its epoch.
    private var unlock: Int?
    private var ask: (@Sendable (Int) async throws -> Void)?

    public init() {}

    /// `ask` returns once the server has confirmed the unlock with that number, and throws
    /// when it has not.
    func connect(_ ask: @escaping @Sendable (Int) async throws -> Void) {
        lock.withLock { self.ask = ask }
    }

    func close(for unlock: Int) {
        lock.withLock { self.unlock = unlock }
    }

    func open() {
        lock.withLock { unlock = nil }
    }

    /// Returns when a request may go out. Otherwise throws: `CancellationError` when the
    /// vault it was for has closed, and a `URLError` for "no connection" when the server
    /// could not be asked, so the caller treats the request as one that got no answer.
    ///
    /// The number is taken once: an answer about a later unlock says nothing about this one.
    public func pass() async throws {
        let (unlock, ask) = lock.withLock { (self.unlock, self.ask) }
        guard let unlock else { return }
        do {
            guard let ask else { throw CancellationError() }
            try await ask(unlock)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw URLError(.notConnectedToInternet)
        }
    }
}

/// One read of the account that several requests wait for. A waiting request that is
/// cancelled stops waiting at once; the read goes on for the others.
@MainActor
final class UnlockQuestion {
    enum Answer: Sendable {
        /// The unlock stands.
        case stands
        /// The vault has closed, or the waiting task was cancelled.
        case ended
        /// The server could not be asked. The next request asks again.
        case failed(any Error)
    }

    private var answer: Answer?
    private var waiting: [Int: CheckedContinuation<Answer, Never>] = [:]
    private var nextId = 0

    func value() async -> Answer {
        if let answer { return answer }
        nextId += 1
        let id = nextId
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .ended)
                } else {
                    waiting[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiting.removeValue(forKey: id)?.resume(returning: .ended)
            }
        }
    }

    /// Only the first answer counts.
    func finish(_ answer: Answer) {
        guard self.answer == nil else { return }
        self.answer = answer
        let waiting = waiting
        self.waiting = [:]
        waiting.values.forEach { $0.resume(returning: answer) }
    }
}
