import CryptoKit
import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// The recording Supabase client the 166 milestone's "Done when" names.
//
// Every request the real supabase-swift client sends goes through `RecordingURLProtocol`,
// which hands it to the `Recorder` registered for its host. Each test gets its own host,
// so tests run in parallel without sharing state, and a request to any other host is
// refused: nothing reaches the network.
//
// The recorder checks each request against `ReadOnlyPolicy`, an allowlist. A request the
// policy does not name is a violation, is answered 403, and fails the test that made it.
// Every email, password, passphrase, token and id here is fake.

/// One request as it went out.
struct RecordedRequest: Sendable, CustomStringConvertible {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    var bodyText: String { String(decoding: body, as: UTF8.self) }

    /// A request for the account's row in `account_vaults`.
    var isVault: Bool { path == "/rest/v1/account_vaults" }
    /// A setup, or a change to the account's key records.
    var isVaultWrite: Bool { isVault && method != "GET" }
    /// The marker for older apps, or anything else sent to `user_metadata`.
    var isMetadataWrite: Bool { method == "PUT" && path == "/auth/v1/user" }

    /// Requests for the row read as `GET vault`, `POST vault` (a setup) and `PATCH vault`.
    /// `address` has the rest.
    var description: String { isVault ? "\(method) vault" : address }

    var address: String {
        query.isEmpty ? "\(method) \(path)" : "\(method) \(path)?\(query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&"))"
    }
}

/// Decides whether the recorder lets a request through.
protocol RequestPolicy: Sendable {
    /// Nil when the request is allowed; otherwise why not.
    func violation(_ request: RecordedRequest) -> String?
}

/// What a read-only client may send. Anything else is a write or something unknown, and
/// fails the test.
///
/// 166-2 extends this for pulls: `GET` and `HEAD` under `/rest/v1/` are already allowed,
/// and a read-only RPC goes in `readOnlyRPCs` by name, with the reason it cannot write.
struct ReadOnlyPolicy: RequestPolicy {
    /// RPCs that only read. Empty in 166-1: sign-in and unlock call none.
    var readOnlyRPCs: Set<String> = []

    /// Nil when the request is allowed; otherwise why not.
    func violation(_ request: RecordedRequest) -> String? {
        let method = request.method.uppercased()
        let path = request.path
        switch (method, path) {
        case ("POST", "/auth/v1/token"):
            // Password sign-in, token refresh and the PKCE code exchange (169-2). None
            // changes account data.
            let grant = request.query["grant_type"]
            return ["password", "refresh_token", "pkce"].contains(grant) ? nil : "token grant \(grant ?? "none")"
        case ("GET", "/auth/v1/user"):
            return nil
        case ("POST", "/auth/v1/logout"):
            // Ends the session. It does not change the account or its metadata.
            return nil
        case ("PUT", "/auth/v1/user"):
            return "updateUser"
        default:
            break
        }
        if path.hasPrefix("/rest/v1/rpc/") {
            let name = String(path.dropFirst("/rest/v1/rpc/".count))
            return readOnlyRPCs.contains(name) ? nil : "RPC \(name)"
        }
        if path.hasPrefix("/rest/v1/") {
            switch method {
            case "GET", "HEAD": return nil
            case "POST": return "insert or upsert \(path)"
            case "PATCH", "PUT": return "update \(path)"
            case "DELETE": return "delete \(path)"
            default: return "\(method) \(path)"
            }
        }
        return "not on the read-only list: \(method) \(path)"
    }
}

/// The read-only list plus the writes the vault procedures make: a change to the account's
/// row, with `allowsSetup` its first row, and the marker for older apps in `user_metadata`.
/// Nothing else ever goes into `user_metadata`: no key record, email, password or other
/// attribute. No other table write, no RPC.
struct MetadataWritePolicy: RequestPolicy {
    var readOnly = ReadOnlyPolicy()
    var allowsSetup = false

    func violation(_ request: RecordedRequest) -> String? {
        let body = (try? JSONDecoder().decode(JSONValue.self, from: request.body))?.objectValue
        if request.isMetadataWrite {
            return body == ["data": .object(MovedMarker.fields)] ? nil : "updateUser with more than the marker: \(request.bodyText.prefix(80))"
        }
        switch request.isVaultWrite ? request.method : "" {
        case "PATCH": return nil
        case "POST": return allowsSetup ? nil : "a setup"
        default: return readOnly.violation(request)
        }
    }
}

/// Records every request for one host and answers it from a fake server.
final class Recorder: @unchecked Sendable {
    let host: String
    let server: FakeSupabaseServer
    let policy: any RequestPolicy
    private let lock = NSLock()
    private var recorded: [RecordedRequest] = []
    private var recordedViolations: [String] = []

    init(policy: any RequestPolicy = ReadOnlyPolicy(), server: FakeSupabaseServer = FakeSupabaseServer()) {
        host = "rec-\(UUID().uuidString.prefix(8).lowercased()).example.test"
        self.policy = policy
        self.server = server
        RecordingURLProtocol.register(self)
    }

    deinit {
        RecordingURLProtocol.unregister(host)
    }

    var requests: [RecordedRequest] { lock.withLock { recorded } }
    var violations: [String] { lock.withLock { recordedViolations } }

    var configuration: SupabaseConfiguration {
        SupabaseConfiguration(host: host, anonKey: "fake-anon-key")!
    }

    /// A URL session whose every request comes here.
    func urlSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    func gateway(
        storage: InMemoryAuthStorage = InMemoryAuthStorage(),
        notePageSize: Int = SupabaseNotePuller.defaultPageSize,
        webSession: (any WebAuthenticationSession)? = nil
    ) -> SupabaseAuthGateway {
        SupabaseAuthGateway(configuration: configuration, urlSession: urlSession(), storage: storage, notePageSize: notePageSize, webSession: webSession)
    }

    func handle(_ request: RecordedRequest) -> FakeSupabaseServer.Reply {
        let violation = policy.violation(request)
        lock.withLock {
            recorded.append(request)
            if let violation { recordedViolations.append("\(violation) (\(request))") }
        }
        if violation != nil {
            return .json(status: 403, ["msg": .string("refused by the read-only recorder")])
        }
        return server.reply(to: request)
    }
}

/// Routes each request to the recorder for its host.
final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorders: [String: Recorder] = [:]

    static func register(_ recorder: Recorder) {
        lock.withLock { recorders[recorder.host] = recorder }
    }

    static func unregister(_ host: String) {
        _ = lock.withLock { recorders.removeValue(forKey: host) }
    }

    // Everything on a session that uses this class comes here; none of it goes out.
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard
            let url = request.url,
            let host = url.host(),
            let recorder = Self.lock.withLock({ Self.recorders[host] })
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: url.path(),
            query: query,
            headers: request.allHTTPHeaderFields ?? [:],
            body: Self.body(of: request)
        )
        if let held = recorder.server.takeHold(for: recorded) {
            // Answer later, on this loading thread's run loop, once the test releases it.
            nonisolated(unsafe) let runLoop = CFRunLoopGetCurrent()
            // A held deletion-status read is answered from the server as it stood when
            // the read arrived, as a slow network delivers an old answer late.
            let early = recorded.method == "GET" && recorded.path.hasPrefix("/rest/v1/account_deletion_requests")
                ? recorder.handle(recorded) : nil
            held.hold { [self] in
                let reply = early ?? recorder.handle(recorded)
                CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { self.deliver(reply, for: url) }
                CFRunLoopWakeUp(runLoop)
            }
            return
        }
        deliver(recorder.handle(recorded), for: url)
    }

    private func deliver(_ reply: FakeSupabaseServer.Reply, for url: URL) {
        switch reply {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .response(let status, let data):
            // The auth server answers in the API version the client asks for.
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "application/json",
                "X-Supabase-Api-Version": "2024-01-01",
            ])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// One request held back until the test opens it.
final class HeldReply: @unchecked Sendable {
    private let lock = NSLock()
    private var release: (() -> Void)?
    private var isOpen = false
    private var watchers: [CheckedContinuation<Void, Never>] = []

    /// Called from the loading thread with the work that answers the request.
    func hold(_ work: @escaping () -> Void) {
        let (runNow, waiting): (Bool, [CheckedContinuation<Void, Never>]) = lock.withLock {
            if isOpen { return (true, []) }
            release = work
            let waiting = watchers
            watchers = []
            return (false, waiting)
        }
        waiting.forEach { $0.resume() }
        if runNow { work() }
    }

    func untilArrived() async {
        await withCheckedContinuation { continuation in
            let arrived = lock.withLock {
                if release != nil { return true }
                watchers.append(continuation)
                return false
            }
            if arrived { continuation.resume() }
        }
    }

    func open() {
        let work: (() -> Void)? = lock.withLock {
            isOpen = true
            defer { release = nil }
            return release
        }
        work?()
    }
}

/// supabase-swift's session storage, in memory. A test that "relaunches" builds a second
/// gateway over the same storage.
final class InMemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    /// Reads throw while set, as a Keychain does before the first unlock after a restart.
    var readsFail = false

    func store(key: String, value: Data) throws { lock.withLock { items[key] = value } }
    func retrieve(key: String) throws -> Data? {
        if readsFail { throw URLError(.noPermissionsToReadFile) }
        return lock.withLock { items[key] }
    }
    func remove(key: String) throws { _ = lock.withLock { items.removeValue(forKey: key) } }

    var isEmpty: Bool { lock.withLock { items.isEmpty } }
    /// The stored values, to tell one stored session from another.
    var snapshot: [String: Data] { lock.withLock { items } }
}

/// A Supabase auth server in memory: password sign-in, refresh, user read, logout. Error
/// bodies use the shape of API version 2024-01-01, which supabase-swift asks for:
/// `{"code": "<error code>", "message": "..."}`.
final class FakeSupabaseServer: @unchecked Sendable {
    enum Reply {
        case response(status: Int, data: Data)
        case failure(URLError)

        static func json(status: Int, _ object: [String: JSONValue]) -> Reply {
            .response(status: status, data: try! JSONEncoder().encode(JSONValue.object(object)))
        }
    }

    struct Account {
        let email: String
        let password: String
        let userId: String
        /// The key records of an account that is set up. Otherwise its `user_metadata`.
        var metadata: [String: JSONValue]
        /// `app_metadata.provider`: "email", or "google" or "github" for an OAuth
        /// account (169-5 uses it to pick the re-auth method).
        var provider = "email"
    }

    private let lock = NSLock()
    private var accounts: [String: Account] = [:]
    /// `account_vaults`, by user id, with the rules of `add_account_vaults.sql`.
    private var vaults: [String: (data: [String: JSONValue], revision: Int)] = [:]
    /// Every access token made, by user. The table trusts one until it runs out, whatever
    /// became of its session.
    private var tableTokens: [String: String] = [:]
    private var accessTokens: [String: String] = [:]
    private var refreshTokens: [String: String] = [:]
    private var signInFailure: Reply?
    private var accountReadScript: [Reply] = []
    private var userReadScript: [Reply] = []
    private var markerScript: [Reply] = []
    private var changeBeforeWrite: (() -> Void)?
    private var refreshScript: [Reply] = []
    private var heldAccountRead: HeldReply?
    private var heldAccountReadSkip = 0
    private var heldUserRead: HeldReply?
    private var heldWrite: HeldReply?
    private var failingRead: (skip: Int, error: URLError)?
    private var writeScript: [WriteReply] = []
    private var readChanges: [(skip: Int, userId: String, change: @Sendable (inout [String: JSONValue]) -> Void)] = []
    /// OAuth codes the fake provider issued, each bound to the PKCE challenge of the
    /// authorize URL it answered. Used once.
    private var oauthCodes: [String: (email: String, challenge: String)] = [:]
    private var heldCodeExchange: HeldReply?
    /// Account deletion (169-5), in `DeletionTestKit.swift`. Guarded by `lock`.
    var deletion = FakeDeletionState()
    /// While set, no request gets an answer: each fails this way.
    private var down: URLError.Code?
    func fail(everyRequestWith code: URLError.Code?) { lock.withLock { down = code } }

    /// How the next write to the row is answered.
    enum WriteReply {
        /// Not applied; answered with this.
        case refuse(Reply)
        /// Applied, then the answer is lost: the client sees this failure.
        case applyThenLose(URLError)
        /// Not applied, and no row back: it named an old revision.
        case matchNoRow
        /// Applied, and sent a second time on the way: the answer is the second one's.
        case applyThenSendAgain
    }
    /// Table rows by user id, then table name, in the order a query ordered by id reads
    /// them. Row-level security in miniature: a token reads only its own user's rows.
    private var tableRows: [String: [String: [JSONValue]]] = [:]
    /// Replies for single table reads, by "table@offset", used once each.
    private var restScript: [String: [Reply]] = [:]
    private var heldRestRead: (key: String, held: HeldReply)?
    /// Lifetime of issued access tokens. Below about 30 seconds supabase-swift treats a
    /// session as expired at once.
    var tokenLifetime: Int {
        get { lock.withLock { lifetime } }
        set { lock.withLock { lifetime = newValue } }
    }
    private var lifetime = 3600

    /// An account that is set up has its key records in its row. In `user_metadata` it has what
    /// migration B leaves there, beside its other fields, so a client that still reads keys
    /// there opens nothing.
    func add(_ account: Account) {
        lock.withLock {
            accounts[account.email] = account
            guard account.metadata["encryption_salt"] != nil else { return }
            accounts[account.email]!.metadata = account.metadata.filter { !$0.key.hasPrefix("encryption_") }.merging(MovedMarker.fields) { $1 }
            vaults[account.userId] = (account.metadata, 1)
        }
    }

    /// Ends every session of the user, as a sign-out on another device or a password
    /// change would. The table still trusts their access tokens (`expireTokens`).
    func revokeAll(userId: String) {
        lock.withLock {
            accessTokens = accessTokens.filter { $0.value != userId }
            refreshTokens = refreshTokens.filter { $0.value != userId }
        }
    }

    /// The access tokens made so far run out: the table refuses them too.
    func expireTokens(userId: String) {
        lock.withLock {
            tableTokens = tableTokens.filter { $0.value != userId }
            accessTokens = accessTokens.filter { $0.value != userId }
        }
    }

    /// The next password sign-ins fail this way.
    func failSignIn(with reply: Reply?) {
        lock.withLock { signInFailure = reply }
    }

    /// The next reads of the row get these replies, whatever the token.
    func scriptAccountReads(_ replies: Reply...) {
        lock.withLock { accountReadScript = replies }
    }

    /// The next `GET /auth/v1/user` requests get these replies, whatever the token.
    func scriptUserReads(_ replies: Reply...) {
        lock.withLock { userReadScript = replies }
    }

    /// The next `PUT /auth/v1/user` requests get these replies and change nothing.
    func scriptMarkers(_ replies: Reply...) {
        lock.withLock { markerScript = replies }
    }

    /// The next refresh-token grants get these replies, and no token is used up.
    func scriptRefreshes(_ replies: Reply...) {
        lock.withLock { refreshScript = replies }
    }

    /// The next read of the row waits until the test opens `held`, then is answered as the
    /// server stands at that moment.
    func holdNextAccountRead(_ held: HeldReply) {
        lock.withLock { heldAccountRead = held }
    }

    /// The next `GET /auth/v1/user` waits until the test opens `held`.
    func holdNextUserRead(_ held: HeldReply) {
        lock.withLock { heldUserRead = held }
    }

    /// Skips `skip` reads of the row, then holds the next one until the test opens `held`.
    func holdAccountRead(afterSkipping skip: Int, _ held: HeldReply) {
        lock.withLock {
            heldAccountRead = held
            heldAccountReadSkip = skip
        }
    }

    /// After `skip` more reads of the row, the next one fails with `error`.
    func failAccountRead(afterSkipping skip: Int, with error: URLError) {
        lock.withLock { failingRead = (skip, error) }
    }

    /// The next write to the row waits until the test opens `held`.
    func holdNextWrite(_ held: HeldReply) {
        lock.withLock { heldWrite = held }
    }

    /// The next writes are answered this way, one each. Then writes apply normally.
    func scriptWrites(_ replies: WriteReply...) {
        lock.withLock { writeScript = replies }
    }

    /// Another device writes the row: after `skip` more reads of it, the next read sees
    /// `change` applied first.
    func changeRecords(afterSkippingReads skip: Int, userId: String, _ change: @escaping @Sendable (inout [String: JSONValue]) -> Void) {
        lock.withLock { readChanges.append((skip, userId, change)) }
    }

    /// Another device writes the row now.
    func changeRecords(userId: String, _ change: (inout [String: JSONValue]) -> Void) {
        lock.withLock { changeRow(userId, change) }
    }

    /// Another device writes the row after this one's last read and before its next write.
    func changeRecordsBeforeNextWrite(userId: String, _ change: @escaping (inout [String: JSONValue]) -> Void) {
        lock.withLock { changeBeforeWrite = { self.changeRow(userId, change) } }
    }

    func setUserMetadata(_ metadata: [String: JSONValue], userId: String) {
        lock.withLock {
            for (email, account) in accounts where account.userId == userId { accounts[email]!.metadata = metadata }
        }
    }

    private func changeRow(_ userId: String, _ change: (inout [String: JSONValue]) -> Void) {
        var row = vaults[userId] ?? ([:], 0)
        change(&row.data)
        vaults[userId] = (row.data, row.revision + 1)
    }

    /// The account's key records as its row holds them now. Nil: it has no row.
    func records(userId: String) -> [String: JSONValue]? {
        lock.withLock { vaults[userId]?.data }
    }

    func revision(userId: String) -> Int? {
        lock.withLock { vaults[userId]?.revision }
    }

    /// The account's `user_metadata` as the server holds it now.
    func userMetadata(userId: String) -> [String: JSONValue]? {
        lock.withLock { accounts.values.first { $0.userId == userId }?.metadata }
    }

    /// Sets the rows `GET /rest/v1/<table>` returns to this user.
    func setRows(_ rows: [JSONValue], table: String, userId: String) {
        lock.withLock { tableRows[userId, default: [:]][table] = rows }
    }

    /// The next read of `table` at `offset` gets this reply instead.
    func scriptRest(table: String, offset: Int, _ replies: Reply...) {
        lock.withLock { restScript["\(table)@\(offset)", default: []].append(contentsOf: replies) }
    }

    /// The next read of `table` at `offset` waits until the test opens `held`.
    func holdRestRead(table: String, offset: Int, _ held: HeldReply) {
        lock.withLock { heldRestRead = ("\(table)@\(offset)", held) }
    }

    /// What the provider and the auth server do between the authorize URL and the
    /// redirect: a new single-use code for `email`, bound to `challenge`.
    func issueOAuthCode(for email: String, challenge: String) -> String {
        let code = UUID().uuidString.lowercased()
        lock.withLock { oauthCodes[code] = (email, challenge) }
        return code
    }

    /// The next PKCE code exchange waits until the test opens `held`.
    func holdNextCodeExchange(_ held: HeldReply) {
        lock.withLock { heldCodeExchange = held }
    }

    func takeHold(for request: RecordedRequest) -> HeldReply? {
        lock.withLock {
            if request.method == "POST", let held = deletion.holds.removeValue(forKey: request.path) {
                return held
            }
            if request.method == "GET", let held = deletion.holds.removeValue(forKey: "GET \(request.path)") {
                return held
            }
            if request.path == "/auth/v1/token", request.query["grant_type"] == "pkce", let held = heldCodeExchange {
                heldCodeExchange = nil
                return held
            }
            if request.isVaultWrite, let held = heldWrite {
                heldWrite = nil
                return held
            }
            if request.method == "GET", request.path.hasPrefix("/rest/v1/"), let hold = heldRestRead,
               hold.key == "\(request.path.dropFirst("/rest/v1/".count))@\(request.query["offset"] ?? "0")" {
                heldRestRead = nil
                return hold.held
            }
            if request.method == "GET", request.path == "/auth/v1/user", let held = heldUserRead {
                heldUserRead = nil
                return held
            }
            guard request.method == "GET", request.isVault, let held = heldAccountRead else { return nil }
            if heldAccountReadSkip > 0 {
                heldAccountReadSkip -= 1
                return nil
            }
            heldAccountRead = nil
            return held
        }
    }

    /// Applies the scheduled changes due at this read. Called with the lock held.
    private func applyReadChanges() {
        var remaining: [(skip: Int, userId: String, change: @Sendable (inout [String: JSONValue]) -> Void)] = []
        for item in readChanges {
            if item.skip > 0 {
                remaining.append((item.skip - 1, item.userId, item.change))
            } else {
                changeRow(item.userId, item.change)
            }
        }
        readChanges = remaining
    }

    func reply(to request: RecordedRequest) -> Reply {
        lock.withLock {
            if let down { return .failure(URLError(down)) }
            if request.method == "GET", request.isVault {
                applyReadChanges()
                if let failing = failingRead {
                    if failing.skip == 0 {
                        failingRead = nil
                        return .failure(failing.error)
                    }
                    failingRead = (failing.skip - 1, failing.error)
                }
            }
            if request.method == "GET", request.isVault, !accountReadScript.isEmpty {
                return accountReadScript.removeFirst()
            }
            if request.method == "GET", request.path == "/auth/v1/user", !userReadScript.isEmpty {
                return userReadScript.removeFirst()
            }
            if request.isMetadataWrite, !markerScript.isEmpty {
                return markerScript.removeFirst()
            }
            if request.path == "/auth/v1/token", request.query["grant_type"] == "refresh_token", !refreshScript.isEmpty {
                return refreshScript.removeFirst()
            }
            if let reply = deletionReply(to: request) {
                return reply
            }
            if request.isVault { return vaultReply(to: request) }
            if request.method == "GET", request.path.hasPrefix("/rest/v1/"), !request.path.hasPrefix("/rest/v1/rpc/") {
                return restRead(request)
            }
            switch (request.method, request.path) {
            case ("POST", "/auth/v1/token") where request.query["grant_type"] == "password":
                if let signInFailure { return signInFailure }
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                guard
                    let email = body?["email"] as? String,
                    let account = accounts[email],
                    account.password == body?["password"] as? String
                else {
                    return .json(status: 400, ["code": .string("invalid_credentials"), "message": .string("Invalid login credentials")])
                }
                return issueSession(for: account)
            case ("POST", "/auth/v1/token") where request.query["grant_type"] == "pkce":
                // GoTrue's PKCE grant: the code, once, with the verifier whose S256 hash
                // is the challenge the authorize URL carried.
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                guard
                    let code = body?["auth_code"] as? String,
                    let verifier = body?["code_verifier"] as? String,
                    let issued = oauthCodes.removeValue(forKey: code),
                    let account = accounts[issued.email]
                else {
                    return .json(status: 404, ["code": .string("flow_state_not_found"), "message": .string("invalid flow state, no valid flow state found")])
                }
                guard Self.s256(verifier) == issued.challenge else {
                    return .json(status: 400, ["code": .string("bad_code_verifier"), "message": .string("code challenge does not match previously saved code verifier")])
                }
                return issueSession(for: account)
            case ("POST", "/auth/v1/token") where request.query["grant_type"] == "refresh_token":
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                guard
                    let token = body?["refresh_token"] as? String,
                    let userId = refreshTokens.removeValue(forKey: token),
                    let account = accounts.values.first(where: { $0.userId == userId })
                else {
                    return .json(status: 400, ["code": .string("refresh_token_not_found"), "message": .string("Invalid Refresh Token: Refresh Token Not Found")])
                }
                return issueSession(for: account)
            case ("GET", "/auth/v1/user"):
                guard
                    let token = request.headers.first(where: { $0.key.lowercased() == "authorization" })?.value.replacingOccurrences(of: "Bearer ", with: ""),
                    let userId = accessTokens[token],
                    let account = accounts.values.first(where: { $0.userId == userId })
                else {
                    return .json(status: 401, ["code": .string("bad_jwt"), "message": .string("invalid JWT")])
                }
                return .response(status: 200, data: try! JSONEncoder().encode(userObject(account)))
            case ("PUT", "/auth/v1/user"):
                // GoTrue merges `data` into `user_metadata` one top-level key at a time:
                // a key replaces that key whole, null deletes it, every other key stays.
                guard
                    let token = request.headers.first(where: { $0.key.lowercased() == "authorization" })?.value.replacingOccurrences(of: "Bearer ", with: ""),
                    let userId = accessTokens[token],
                    let email = accounts.first(where: { $0.value.userId == userId })?.key
                else {
                    return .json(status: 401, ["code": .string("bad_jwt"), "message": .string("invalid JWT")])
                }
                guard
                    case .object(let body)? = try? JSONDecoder().decode(JSONValue.self, from: request.body),
                    case .object(let data)? = body["data"]
                else {
                    return .json(status: 400, ["code": .string("bad_json"), "message": .string("bad body")])
                }
                for (key, value) in data {
                    if value == .null {
                        accounts[email]!.metadata.removeValue(forKey: key)
                    } else {
                        accounts[email]!.metadata[key] = value
                    }
                }
                return .response(status: 200, data: try! JSONEncoder().encode(userObject(accounts[email]!)))
            case ("POST", "/auth/v1/logout"):
                if
                    let token = request.headers.first(where: { $0.key.lowercased() == "authorization" })?.value.replacingOccurrences(of: "Bearer ", with: ""),
                    let userId = accessTokens.removeValue(forKey: token),
                    request.query["scope"] != "local"
                {
                    accessTokens = accessTokens.filter { $0.value != userId }
                    refreshTokens = refreshTokens.filter { $0.value != userId }
                }
                return .response(status: 204, data: Data())
            default:
                return .json(status: 404, ["msg": .string("not found")])
            }
        }
    }

    // MARK: `account_vaults`

    /// A read or a write of the row, as PostgREST answers it. Called with the lock held.
    private func vaultReply(to request: RecordedRequest) -> Reply {
        func rows(_ status: Int, _ rows: [JSONValue]) -> Reply {
            .response(status: status, data: try! JSONEncoder().encode(JSONValue.array(rows)))
        }
        guard let token = Self.token(of: request), let userId = tableTokens[token] else {
            return .json(status: 401, ["code": .string("PGRST301"), "message": .string("JWT expired"), "details": .null, "hint": .null])
        }
        func row() -> JSONValue? {
            vaults[userId].map { .object(["user_id": .string(userId), "data": .object($0.data), "revision": .integer($0.revision)]) }
        }
        precondition(request.query["select"] == "user_id,data,revision")
        if request.method == "GET" {
            precondition(Set(request.query.keys) == ["select", "user_id"])
            // Row-level security: a token sees its own row only.
            return rows(200, request.query["user_id"] == "eq.\(userId)" ? [row()].compactMap(\.self) : [])
        }
        precondition(request.headers["Prefer"] == "return=representation")
        changeBeforeWrite?()
        changeBeforeWrite = nil
        let script = writeScript.isEmpty ? nil : writeScript.removeFirst()
        if case .refuse(let reply)? = script { return reply }
        if case .matchNoRow? = script { return rows(200, []) }
        if let refused = writeVault(request, userId: userId) { return refused }
        if case .applyThenLose(let error)? = script { return .failure(error) }
        if case .applyThenSendAgain? = script { return writeVault(request, userId: userId)! }
        return rows(request.method == "POST" ? 201 : 200, [row()!])
    }

    /// `add_account_vaults.sql`: the column grants, the two triggers, the shape check and the
    /// primary key, in the order Postgres takes them. Nil when it was written.
    private func writeVault(_ request: RecordedRequest, userId: String) -> Reply? {
        func refused(_ message: String, status: Int = 400, code: String = "23514") -> Reply {
            .json(status: status, ["code": .string(code), "message": .string(message), "details": .null, "hint": .null])
        }
        let body = (try? JSONDecoder().decode(JSONValue.self, from: request.body))?.objectValue ?? [:]
        let isSetup = request.method == "POST"
        guard Set(body.keys).isSubset(of: isSetup ? ["data"] : ["data", "revision"]) else {
            return refused("permission denied for table account_vaults", status: 403, code: "42501")
        }
        let stored = vaults[userId]
        let sent = body["data"]?.objectValue
        let salt = sent?["encryption_salt"]?.stringValue ?? ""
        let hasShape = sent != nil && !["", MovedMarker.salt].contains(salt) && request.body.count <= 16_384
        if isSetup {
            precondition(Set(request.query.keys) == ["select"])
            let userMetadata = accounts.values.first { $0.userId == userId }?.metadata ?? [:]
            if stored == nil, ["encryption_salt", "vault"].contains(where: { (userMetadata[$0] ?? .null) != .null }) {
                return refused("account_vaults: this account already has a key in user_metadata")
            }
            guard hasShape else { return refused("account_vaults_shape") }
            guard stored == nil else {
                return refused("duplicate key value violates unique constraint", status: 409, code: "23505")
            }
            vaults[userId] = (sent!, 1)
            return nil
        }
        // An update that names no revision would reach the trigger. The client never sends one.
        precondition(Set(request.query.keys) == ["select", "user_id", "revision"])
        guard let stored, request.query["user_id"] == "eq.\(userId)", request.query["revision"] == "eq.\(stored.revision)" else {
            return .response(status: 200, data: Data("[]".utf8))
        }
        guard body["revision"] == .integer(stored.revision + 1) else { return refused("account_vaults: stale revision") }
        let before = stored.data["vault"]?.objectValue, after = sent?["vault"]?.objectValue
        if (stored.data["vault"] ?? .null) != .null, (sent?["vault"] ?? .null) == .null {
            return refused("account_vaults: the vault cannot be removed")
        }
        let counters: [(String, ([String: JSONValue]?) -> JSONValue?)] = [
            ("wrapVersion", { $0?["wrapVersion"] }),
            ("keyCheckVersion", { $0?["keyCheckVersion"] }),
            ("recoveryVersion", { $0?["recoveryWrap"]?.objectValue?["recoveryVersion"] }),
        ]
        for (name, value) in counters {
            guard case .integer(let old)? = value(before) else { continue }
            guard case .integer(let new)? = value(after), new >= old else {
                return refused("account_vaults: \(name) cannot go down")
            }
        }
        guard hasShape else { return refused("account_vaults_shape") }
        vaults[userId] = (sent!, stored.revision + 1)
        return nil
    }

    private static func token(of request: RecordedRequest) -> String? {
        request.headers.first { $0.key.lowercased() == "authorization" }?.value.replacingOccurrences(of: "Bearer ", with: "")
    }

    /// The user id behind a request's bearer token. Called with the lock held.
    func userId(of request: RecordedRequest) -> String? {
        guard let token = request.headers.first(where: { $0.key.lowercased() == "authorization" })?.value.replacingOccurrences(of: "Bearer ", with: "") else { return nil }
        return accessTokens[token]
    }

    /// The account with this id. Called with the lock held.
    func accountRecord(userId: String) -> Account? {
        accounts.values.first { $0.userId == userId }
    }

    /// Runs `body` with the lock held, for the deletion kit.
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        try lock.withLock(body)
    }

    /// A PostgREST read: `offset` and `limit` as supabase-swift's `range` sends them.
    /// Called with the lock held.
    private func restRead(_ request: RecordedRequest) -> Reply {
        let table = String(request.path.dropFirst("/rest/v1/".count))
        let offset = Int(request.query["offset"] ?? "0") ?? 0
        if var script = restScript["\(table)@\(offset)"], !script.isEmpty {
            let reply = script.removeFirst()
            restScript["\(table)@\(offset)"] = script
            return reply
        }
        guard
            let token = request.headers.first(where: { $0.key.lowercased() == "authorization" })?.value.replacingOccurrences(of: "Bearer ", with: ""),
            let userId = accessTokens[token]
        else {
            return .json(status: 401, ["code": .string("PGRST301"), "message": .string("JWT expired"), "details": .null, "hint": .null])
        }
        let rows = tableRows[userId]?[table] ?? []
        let limit = Int(request.query["limit"] ?? "") ?? rows.count
        let page = Array(rows.dropFirst(offset).prefix(limit))
        return .response(status: 200, data: try! JSONEncoder().encode(JSONValue.array(page)))
    }

    private func issueSession(for account: Account) -> Reply {
        let access = Self.fakeJWT(sub: account.userId, lifetime: lifetime)
        let refresh = "refresh-\(UUID().uuidString.lowercased())"
        accessTokens[access] = account.userId
        tableTokens[access] = account.userId
        refreshTokens[refresh] = account.userId
        let session: JSONValue = .object([
            "access_token": .string(access),
            "token_type": .string("bearer"),
            "expires_in": .integer(lifetime),
            "expires_at": .integer(Int(Date().timeIntervalSince1970) + lifetime),
            "refresh_token": .string(refresh),
            "user": userObject(account),
        ])
        return .response(status: 200, data: try! JSONEncoder().encode(session))
    }

    private func userObject(_ account: Account) -> JSONValue {
        .object([
            "id": .string(account.userId),
            "aud": .string("authenticated"),
            "role": .string("authenticated"),
            "email": .string(account.email),
            "created_at": .string("2026-01-01T00:00:00Z"),
            "updated_at": .string("2026-01-01T00:00:00Z"),
            "app_metadata": .object(["provider": .string(account.provider)]),
            "user_metadata": .object(account.metadata),
        ])
    }

    /// PKCE S256: base64url of SHA-256, no padding.
    static func s256(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func fakeJWT(sub: String, lifetime: Int) -> String {
        func encode(_ object: [String: JSONValue]) -> String {
            try! JSONEncoder().encode(JSONValue.object(object)).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = encode(["alg": .string("HS256"), "typ": .string("JWT")])
        let payload = encode([
            "sub": .string(sub),
            "exp": .integer(Int(Date().timeIntervalSince1970) + lifetime),
            "session_id": .string(UUID().uuidString.lowercased()),
            "role": .string("authenticated"),
        ])
        return "\(header).\(payload).fake-signature"
    }
}

// MARK: Vector accounts

/// The vault accounts from web-vectors.json, written by the web code.
struct VectorAccounts: Decodable {
    struct Attempt: Decodable {
        let passphrase: String
        let result: String
        let masterKeyHex: String?
        let writes: [[String: JSONValue]]
    }
    struct Account: Decodable {
        let name: String
        let userId: String
        let metadata: [String: JSONValue]
        let attempts: [Attempt]

        var email: String { "\(name)@example.invalid" }
        var rightPassphrase: String { attempts.first { $0.result == "unlocked" }!.passphrase }
        var wrongPassphrase: String { attempts.first { $0.result == "wrong" }?.passphrase ?? "not the passphrase at all" }
        var masterKeyHex: String? { attempts.first { $0.result == "unlocked" }?.masterKeyHex }
    }
    private struct File: Decodable {
        struct Vault: Decodable { let accounts: [Account] }
        let vault: Vault
    }

    static let password = "fake-password-1"

    static let all: [Account] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // YidhanSupabaseTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // YidhanCore
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // the repo root
            .appendingPathComponent("tests/contract-fixtures/web-vectors.json")
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).vault.accounts
        } catch {
            fatalError("web-vectors.json did not load: \(error)")
        }
    }()

    static func named(_ name: String) -> Account {
        guard let account = all.first(where: { $0.name == name }) else { fatalError("no account vector named \(name)") }
        return account
    }
}

extension FakeSupabaseServer {
    func add(_ account: VectorAccounts.Account) {
        add(Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: account.metadata))
    }
}

func hex(_ key: MasterKey) -> String {
    key.bytes.map { String(format: "%02x", $0) }.joined()
}
