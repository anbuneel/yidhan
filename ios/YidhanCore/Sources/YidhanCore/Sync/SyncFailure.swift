import Foundation

/// Why one queue entry failed to send, in structured form.
///
/// Retry is decided from the HTTP status, the Postgres or PostgREST code, and the
/// `URLError` code. Never from the message: matching words such as "network" can turn
/// a deterministic refusal (RLS, validation) into an endless retry
/// (`isRetryableError` in `src/services/syncEngine.ts`).
public struct SyncFailure: Error, Equatable, Sendable {
    /// HTTP status, when the server answered.
    public let status: Int?
    /// Postgres or PostgREST code, such as `23503` or `PGRST301`.
    public let code: String?
    /// The transport failure, when the request did not complete.
    public let urlError: URLError.Code?
    /// The transport says the failure is worth retrying, with a reason
    /// (`RetryableSyncError` on the web).
    public let explicitlyRetryable: Bool
    /// The send was cancelled: the drain stopped (lock, sign-out) or the task was
    /// cancelled. Nothing is recorded; the entry stays as it was.
    public let isCancellation: Bool
    /// For the entry's `lastError` only. Never read to decide anything.
    public let message: String

    public init(
        status: Int? = nil,
        code: String? = nil,
        urlError: URLError.Code? = nil,
        explicitlyRetryable: Bool = false,
        isCancellation: Bool = false,
        message: String
    ) {
        self.status = status
        self.code = code
        self.urlError = urlError
        self.explicitlyRetryable = explicitlyRetryable
        self.isCancellation = isCancellation || urlError == .cancelled
        self.message = message
    }

    public static func server(status: Int?, code: String?, message: String) -> SyncFailure {
        SyncFailure(status: status, code: code, message: message)
    }

    public static func transport(_ error: URLError) -> SyncFailure {
        SyncFailure(urlError: error.code, message: error.localizedDescription)
    }

    public static func retryable(_ message: String) -> SyncFailure {
        SyncFailure(explicitlyRetryable: true, message: message)
    }

    public static let cancelled = SyncFailure(isCancellation: true, message: "Cancelled")

    /// `TRANSIENT_ERROR_CODES` on the web, less its Node transport codes, which
    /// `URLError` covers here.
    public static let transientCodes: Set<String> = [
        // Postgres serialization, deadlock, lock not available.
        "40001", "40P01", "55P03",
        // A noteTag racing the note or tag it depends on.
        "23503",
        // PostgREST JWT refresh race.
        "PGRST301",
    ]

    /// Transport failures that may clear on their own. The web retries every fetch
    /// `TypeError`; this list is narrower. A bad URL or an untrusted certificate will
    /// not fix itself, so it blocks.
    public static let transientURLErrors: Set<URLError.Code> = [
        .timedOut,
        .cannotFindHost,
        .cannotConnectToHost,
        .networkConnectionLost,
        .dnsLookupFailed,
        .notConnectedToInternet,
        .internationalRoamingOff,
        .callIsActive,
        .dataNotAllowed,
        .secureConnectionFailed,
        .backgroundSessionWasDisconnected,
    ]

    /// `isRetryableError`. A cancellation is not a retry: it is not recorded at all.
    public var isRetryable: Bool {
        if explicitlyRetryable { return true }
        if let urlError, Self.transientURLErrors.contains(urlError) { return true }
        if let status, status == 408 || status == 425 || status == 429 || status >= 500 { return true }
        if let code, Self.transientCodes.contains(code) { return true }
        return false
    }

    /// The request got no answer: no connection, or it was lost on the way. It says
    /// nothing about the change, so it does not count towards the five tries
    /// (`DECISIONS.md`, 2026-12-25, "A dropped connection never blocks a queued change").
    /// A URL or certificate that will never work is not this: it blocks.
    public var isUnanswered: Bool {
        guard status == nil, let urlError else { return false }
        return Self.transientURLErrors.contains(urlError)
    }

    /// `getErrorMessage`: the code in front, so a blocked entry can be diagnosed.
    public var lastErrorText: String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed.isEmpty ? "Unknown sync failure" : trimmed
        if let code, !code.isEmpty { return "[\(code)] \(text)" }
        return text
    }
}
