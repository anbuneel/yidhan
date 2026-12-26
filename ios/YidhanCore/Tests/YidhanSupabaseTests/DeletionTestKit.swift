import CryptoKit
import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// The fake server's account deletion (169-5): `confirm-sensitive-action`,
// `request_account_deletion`, `cancel_account_deletion` and the
// `account_deletion_requests` read, modelled on
// `supabase/functions/confirm-sensitive-action/index.ts` and
// `supabase/migrations/add_account_deletion_workflow.sql`. Every password, code and token
// here is fake.

/// What the fake server holds for deletion. Guarded by the server's lock.
struct FakeDeletionState {
    struct Confirmation {
        let userId: String
        var expiresAt: Date
        var consumed = false
    }

    /// Rows of `account_deletion_requests`, by user id.
    var rows: [String: [String: JSONValue]] = [:]
    /// Minted tokens by SHA-256 hex, as the table keeps them.
    var confirmations: [String: Confirmation] = [:]
    /// The last code emailed to each user.
    var codes: [String: String] = [:]
    /// Every token the function returned, in order, so a test can reuse one.
    var issuedTokens: [String] = []
    /// Replies to send instead of the real answer, by path, once each.
    var scripted: [String: [FakeSupabaseServer.Reply]] = [:]
    /// Holds for the next POST to a path.
    var holds: [String: HeldReply] = [:]
    /// The server's clock, which a test can move.
    var now = Date()
}

extension FakeSupabaseServer {
    // MARK: Test controls

    func emailedCode(for userId: String) -> String? {
        withLock { deletion.codes[userId] }
    }

    var issuedTokens: [String] { withLock { deletion.issuedTokens } }

    func deletionRow(for userId: String) -> [String: JSONValue]? {
        withLock { deletion.rows[userId] }
    }

    func setDeletionRow(_ row: [String: JSONValue], for userId: String) {
        withLock { deletion.rows[userId] = row }
    }

    /// Moves the server's clock, so tokens expire.
    func advanceDeletionClock(by seconds: TimeInterval) {
        withLock { deletion.now = deletion.now.addingTimeInterval(seconds) }
    }

    func scriptDeletion(path: String, _ replies: Reply...) {
        withLock { deletion.scripted[path, default: []].append(contentsOf: replies) }
    }

    func holdNextPost(to path: String, _ held: HeldReply) {
        withLock { deletion.holds[path] = held }
    }

    /// Holds the next read of the deletion status.
    func holdNextDeletionStatusRead(_ held: HeldReply) {
        withLock { deletion.holds["GET /rest/v1/account_deletion_requests"] = held }
    }

    /// A pending request, as `request_account_deletion` would write it.
    static func pendingRow(userId: String, releaseAt: Date) -> [String: JSONValue] {
        [
            "user_id": .string(userId),
            "requested_at": .string(timestamp(releaseAt.addingTimeInterval(-14 * 86_400))),
            "release_at": .string(timestamp(releaseAt)),
            "cancelled_at": .null,
            "status": .string("pending"),
            "attempt_count": .integer(0),
        ]
    }

    /// As PostgREST writes a `timestamptz`: microseconds and an offset.
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let text = formatter.string(from: date) // 2026-12-28T10:00:00.123Z
        return text.replacingOccurrences(of: "Z", with: "456+00:00")
    }

    // MARK: Server

    /// Nil when the request is not a deletion call. Called with the lock held.
    func deletionReply(to request: RecordedRequest) -> Reply? {
        let path = request.path
        let isDeletion = path == "/functions/v1/confirm-sensitive-action"
            || path == "/rest/v1/rpc/request_account_deletion"
            || path == "/rest/v1/rpc/cancel_account_deletion"
            || path == "/rest/v1/account_deletion_requests"
        guard isDeletion else { return nil }
        if var script = deletion.scripted[path], !script.isEmpty {
            let reply = script.removeFirst()
            deletion.scripted[path] = script
            return reply
        }
        guard let userId = userId(of: request), let account = accountRecord(userId: userId) else {
            return .json(status: 401, ["code": .string("PGRST301"), "message": .string("JWT expired")])
        }
        let body = (try? JSONDecoder().decode(JSONValue.self, from: request.body))?.objectValue ?? [:]

        switch (request.method, path) {
        case ("GET", "/rest/v1/account_deletion_requests"):
            // RLS: the caller's own row only.
            let rows = deletion.rows[userId].map { [JSONValue.object($0)] } ?? []
            return .response(status: 200, data: try! JSONEncoder().encode(JSONValue.array(rows)))

        case ("POST", "/functions/v1/confirm-sensitive-action"):
            guard body["action"] == .string("account_deletion") else {
                return .json(status: 400, ["error": .string("Unsupported sensitive action")])
            }
            switch body["method"]?.stringValue ?? "password" {
            case "email_otp_start":
                deletion.codes[userId] = String(format: "%06d", Int.random(in: 0..<1_000_000))
                return .json(status: 200, ["otpSent": .bool(true)])
            case "email_otp_verify":
                guard let otp = body["otp"]?.stringValue else {
                    return .json(status: 400, ["error": .string("Verification code is required")])
                }
                guard let code = deletion.codes[userId], code == otp else {
                    return .json(status: 401, ["error": .string("Verification failed")])
                }
                deletion.codes[userId] = nil
                return mint(for: userId)
            default:
                guard let password = body["password"]?.stringValue else {
                    return .json(status: 400, ["error": .string("Password is required")])
                }
                // `signInWithPassword` with the account's email. An OAuth account has no
                // password, so nothing matches.
                guard account.provider == "email", account.password == password else {
                    return .json(status: 401, ["error": .string("Verification failed")])
                }
                return mint(for: userId)
            }

        case ("POST", "/rest/v1/rpc/request_account_deletion"):
            let refused = Reply.json(status: 403, [
                "code": .string("42501"),
                "message": .string("Fresh confirmation is required to request account deletion."),
                "details": .null, "hint": .null,
            ])
            guard let token = body["confirmation_token"]?.stringValue, token.utf8.count >= 32 else { return refused }
            let hash = Self.sha256Hex(token)
            guard
                var confirmation = deletion.confirmations[hash],
                confirmation.userId == userId,
                !confirmation.consumed,
                confirmation.expiresAt > deletion.now
            else {
                return refused
            }
            confirmation.consumed = true
            deletion.confirmations[hash] = confirmation
            if deletion.rows[userId]?["status"] == .string("processing") {
                return .json(status: 400, ["code": .string("55000"), "message": .string("Account deletion is already being processed.")])
            }
            let row = Self.pendingRow(userId: userId, releaseAt: deletion.now.addingTimeInterval(14 * 86_400))
            deletion.rows[userId] = row
            return .response(status: 200, data: try! JSONEncoder().encode(JSONValue.object(row)))

        case ("POST", "/rest/v1/rpc/cancel_account_deletion"):
            guard
                var row = deletion.rows[userId],
                let status = row["status"]?.stringValue,
                ["pending", "failed", "processing"].contains(status)
            else {
                return .response(status: 200, data: Data("null".utf8))
            }
            row["status"] = .string("cancelled")
            row["cancelled_at"] = .string(Self.timestamp(deletion.now))
            deletion.rows[userId] = row
            return .response(status: 200, data: try! JSONEncoder().encode(JSONValue.object(row)))

        default:
            return .json(status: 405, ["error": .string("Method not allowed")])
        }
    }

    /// `mintConfirmation`: a random token, its hash stored, ten minutes.
    private func mint(for userId: String) -> Reply {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let expires = deletion.now.addingTimeInterval(600)
        deletion.confirmations[Self.sha256Hex(token)] = FakeDeletionState.Confirmation(userId: userId, expiresAt: expires)
        deletion.issuedTokens.append(token)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return .json(status: 200, ["confirmationToken": .string(token), "expiresAt": .string(formatter.string(from: expires))])
    }

    static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The read-only list plus exactly the deletion calls: the confirmation function, the
/// request and the cancel. No metadata write, no other RPC, no table write.
struct DeletionPolicy: RequestPolicy {
    var readOnly = ReadOnlyPolicy()

    func violation(_ request: RecordedRequest) -> String? {
        switch (request.method.uppercased(), request.path) {
        case ("POST", "/functions/v1/confirm-sensitive-action"),
             ("POST", "/rest/v1/rpc/request_account_deletion"),
             ("POST", "/rest/v1/rpc/cancel_account_deletion"):
            return nil
        default:
            return readOnly.violation(request)
        }
    }
}

extension Recorder {
    /// The deletion calls that went out, in order, without the sign-in and reads.
    var deletionCalls: [String] {
        requests.compactMap { request in
            switch request.path {
            case "/functions/v1/confirm-sensitive-action":
                let method = (try? JSONDecoder().decode(JSONValue.self, from: request.body))?.objectValue?["method"]?.stringValue ?? "?"
                return "confirm \(method)"
            case "/rest/v1/rpc/request_account_deletion": return "request"
            case "/rest/v1/rpc/cancel_account_deletion": return "cancel"
            case "/rest/v1/account_deletion_requests": return "status"
            default: return nil
            }
        }
    }

    /// Request bodies and headers, for scanning for secrets.
    var allSentText: String {
        requests.map { "\($0.description) \($0.bodyText)" }.joined(separator: "\n")
    }
}

/// An account for the deletion tests. It is set up (has a vault), so it unlocks.
@MainActor
enum DeletionAccounts {
    nonisolated static let passwordUser = VectorAccounts.named("migrated")

    static func signedInAndUnlocked(recorder: Recorder, provider: String = "email", clock: WriteTestClock = WriteTestClock()) async -> AppSession {
        let account = passwordUser
        recorder.server.add(FakeSupabaseServer.Account(
            email: account.email, password: VectorAccounts.password, userId: account.userId,
            metadata: account.metadata, provider: provider
        ))
        let session = AppSession(gateway: recorder.gateway(), now: clock.now)
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        await session.followUpsFinished()
        return session
    }
}
