import Foundation
import Supabase
import YidhanCore

/// `AccountDeletionGateway` over the server flow the web uses
/// (`src/services/accountDeletion.ts`). Five requests, and no others:
///
/// - `GET /rest/v1/account_deletion_requests`: the status. RLS returns only the
///   caller's row; the query names the user too.
/// - `POST /functions/v1/confirm-sensitive-action` with `{action, method, password}`,
///   `{action, method: "email_otp_start"}` or `{action, method: "email_otp_verify", otp}`.
/// - `POST /rest/v1/rpc/request_account_deletion` with `{confirmation_token}`.
/// - `POST /rest/v1/rpc/cancel_account_deletion` with `{}`.
///
/// Each call takes the stored session and sends nothing when its user is not the one the
/// call is for. Each request is sent once, never retried here. No error carries the
/// server's text, the password, the code or the token.
struct SupabaseAccountDeletion: AccountDeletionGateway {
    let client: SupabaseClient
    let baseURL: URL
    let anonKey: String
    let urlSession: GatedSession

    static let functionPath = "functions/v1/confirm-sensitive-action"
    static let requestPath = "rest/v1/rpc/request_account_deletion"
    static let cancelPath = "rest/v1/rpc/cancel_account_deletion"
    static let statusPath = "rest/v1/account_deletion_requests"

    func identity(for userId: LowercaseUUID) async throws -> DeletionIdentity {
        // The stored session's user carries the provider and identities; no request.
        let user = try await session(for: userId).user
        let provider: String? = if case .string(let value)? = user.appMetadata["provider"] { value } else { nil }
        let identities = (user.identities ?? []).map(\.provider)
        return DeletionIdentity(method: DeletionIdentity.method(provider: provider, identityProviders: identities), email: user.email)
    }

    func deletionStatus(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? {
        let session = try await session(for: userId)
        var components = URLComponents(url: baseURL.appending(path: Self.statusPath), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "select", value: "*"),
            URLQueryItem(name: "user_id", value: "eq.\(userId.value)"),
        ]
        let (status, data) = try await send("GET", components.url!, body: nil, session: session)
        guard (200..<300).contains(status) else { throw Self.failure(status: status, data: data) }
        guard case .array(let rows)? = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw AuthGatewayError.server(message: "")
        }
        guard let first = rows.first else { return nil }
        return try Self.request(from: first)
    }

    func confirm(password: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation {
        try await confirmation(for: userId, body: [
            "action": .string("account_deletion"),
            "method": .string("password"),
            "password": .string(password),
        ])
    }

    func sendCode(for userId: LowercaseUUID) async throws {
        let session = try await session(for: userId)
        let (status, data) = try await send("POST", baseURL.appending(path: Self.functionPath), body: [
            "action": .string("account_deletion"),
            "method": .string("email_otp_start"),
        ], session: session)
        guard (200..<300).contains(status) else {
            if status == 401 { throw AccountDeletionError.codeNotSent }
            throw Self.failure(status: status, data: data)
        }
        guard
            case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: data),
            object["otpSent"] == .bool(true)
        else {
            throw AccountDeletionError.codeNotSent
        }
    }

    func confirm(code: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation {
        try await confirmation(for: userId, body: [
            "action": .string("account_deletion"),
            "method": .string("email_otp_verify"),
            "otp": .string(code),
        ])
    }

    func requestDeletion(with confirmation: DeletionConfirmation) async throws -> AccountDeletionStatus {
        // The token names its user. Another account's session never sends it.
        let session = try await session(for: confirmation.userId)
        let (status, data) = try await send("POST", baseURL.appending(path: Self.requestPath), body: [
            "confirmation_token": .string(confirmation.token),
        ], session: session)
        guard (200..<300).contains(status) else { throw Self.failure(status: status, data: data) }
        guard let request = try Self.optionalRequest(from: data) else { throw AuthGatewayError.server(message: "") }
        return request
    }

    func cancelDeletion(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? {
        let session = try await session(for: userId)
        let (status, data) = try await send("POST", baseURL.appending(path: Self.cancelPath), body: [:], session: session)
        guard (200..<300).contains(status) else { throw Self.failure(status: status, data: data) }
        return try Self.optionalRequest(from: data)
    }

    // MARK: Wire

    /// The stored session, refreshed if it expired, and only if it is `userId`'s.
    private func session(for userId: LowercaseUUID) async throws -> Session {
        let session: Session
        do {
            session = try await client.auth.session
        } catch {
            throw SupabaseAuthGateway.classify(error)
        }
        guard LowercaseUUID(session.user.id) == userId else { throw AccountDeletionError.accountChanged }
        return session
    }

    private func confirmation(for userId: LowercaseUUID, body: [String: JSONValue]) async throws -> DeletionConfirmation {
        let session = try await session(for: userId)
        let (status, data) = try await send("POST", baseURL.appending(path: Self.functionPath), body: body, session: session)
        // 401: the password or code was wrong ("Verification failed"), or the session was
        // refused. Either way nothing was confirmed.
        if status == 401 { throw AccountDeletionError.verificationFailed }
        guard (200..<300).contains(status) else { throw Self.failure(status: status, data: data) }
        guard
            case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: data),
            let token = object["confirmationToken"]?.stringValue,
            token.utf8.count >= 32,
            let expires = object["expiresAt"]?.stringValue
        else {
            throw AuthGatewayError.server(message: "")
        }
        return DeletionConfirmation(userId: userId, token: token, expiresAt: Self.date(expires))
    }

    private func send(_ method: String, _ url: URL, body: [String: JSONValue]?, session: Session) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        }
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AuthGatewayError.server(message: "") }
            return (http.statusCode, data)
        } catch let error as AuthGatewayError {
            throw error
        } catch {
            throw SupabaseAuthGateway.isNetwork(error) ? AuthGatewayError.network : AuthGatewayError.server(message: "")
        }
    }

    /// A refused call. The server's text is read only for its Postgres code.
    static func failure(status: Int, data: Data) -> any Error {
        if case .object(let object)? = try? JSONDecoder().decode(JSONValue.self, from: data) {
            switch object["code"]?.stringValue {
            case "42501": return AccountDeletionError.confirmationRefused
            case "55000": return AccountDeletionError.alreadyProcessing
            default: break
            }
        }
        return AuthGatewayError.server(message: "")
    }

    /// An RPC that returns one row, or `null`, or a row of nulls (PL/pgSQL `RETURN NULL`
    /// for a row type).
    static func optionalRequest(from data: Data) throws -> AccountDeletionStatus? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw AuthGatewayError.server(message: "") }
        switch value {
        case .null:
            return nil
        case .object(let object) where object["user_id"] == nil || object["user_id"] == .null:
            return nil
        case .array(let rows):
            guard let first = rows.first else { return nil }
            return try request(from: first)
        default:
            return try request(from: value)
        }
    }

    static func request(from value: JSONValue) throws -> AccountDeletionStatus {
        guard
            case .object(let row) = value,
            let release = row["release_at"]?.stringValue.flatMap(date)
        else {
            throw AuthGatewayError.server(message: "")
        }
        let cancelled = row["cancelled_at"]?.stringValue.flatMap(date)
        return AccountDeletionStatus(
            state: row["status"]?.stringValue.flatMap(AccountDeletionStatus.State.init(rawValue:)),
            releaseAt: release,
            cancelledAt: cancelled
        )
    }

    /// A Postgres `timestamptz` as PostgREST writes it (`2026-12-28T10:00:00.123456+00:00`),
    /// or an ISO 8601 date from the function (`...123Z`).
    static func date(_ text: String) -> Date? {
        // Foundation reads at most milliseconds; keep three digits of the fraction.
        var trimmed = text
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
            let rest = text[text.index(after: dot)...].dropFirst(digits.count)
            trimmed = String(text[..<dot]) + "." + String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0) + rest
        }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: trimmed) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: trimmed)
    }
}
