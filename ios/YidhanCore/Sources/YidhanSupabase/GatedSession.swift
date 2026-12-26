import Foundation
import YidhanCore

/// The URL session every request to the server goes through, behind the session's one gate
/// (`RequestGate`). The parts that send take this type and not a `URLSession`, so none can
/// go around the gate. The read of the account is the only one that does, because the gate
/// itself may wait for it; `GatedSessionSourceTests` checks that no other file names a
/// `URLSession`.
struct GatedSession: Sendable {
    private let urlSession: URLSession
    private let gate: RequestGate

    init(_ urlSession: URLSession, gate: RequestGate) {
        self.urlSession = urlSession
        self.gate = gate
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await gate.pass()
        return try await urlSession.data(for: request)
    }
}
