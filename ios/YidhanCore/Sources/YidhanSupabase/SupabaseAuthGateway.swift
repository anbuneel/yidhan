import CryptoKit
import Foundation
import Supabase
import YidhanCore

/// `AuthGateway` over supabase-swift: email and password sign-in, Google and GitHub
/// sign-in with PKCE, sign-out, session restore, a fresh read of the account's key records,
/// the library pull, and `metadataStore` and `accountSetupStore` for the vault procedures.
/// Besides those stores, the only writes are the marker for older apps
/// (`markMetadataMoved`) and the deletion request and its cancel
/// (`SupabaseAccountDeletion`, 169-5). The library pull only reads.
///
/// The auth session (access and refresh token) is kept by supabase-swift in its storage,
/// the Keychain by default, so a launch can restore it. That is the sign-in, not the
/// vault: the vault keys never leave `VaultKeyHolder`.
public final class SupabaseAuthGateway: AuthGateway {
    public let client: SupabaseClient
    public let metadataReader: any AccountMetadataReader
    /// Reads notes, tags and note-tag links (166-2). Read-only.
    public let notePuller: (any NotePuller)?

    private let configuration: SupabaseConfiguration
    /// Every request but the read of the account, and what supabase-swift's auth client
    /// sends itself: the token calls and the server sign-out.
    let requests: GatedSession
    let gate = RequestGate()
    private let reader: SupabaseMetadataReader
    private let storage: SignInStorage
    /// The browser sheet for Google and GitHub. Nil: no OAuth sign-in.
    private let webSession: (any WebAuthenticationSession)?
    /// Internal, so a test can wait until a flow is really waiting.
    let oauthFlows = OAuthFlows()
    /// The deletion status, re-auth, request and cancel (169-5).
    private let deletion: SupabaseAccountDeletion
    /// Tests only: runs after the authorize URL is built and before the sheet step, so a
    /// test can cancel in that gap.
    nonisolated(unsafe) var beforeSheet: (@Sendable () async -> Void)?

    /// Where supabase-swift keeps the PKCE verifier between the authorize URL and the
    /// exchange: its auth storage key plus `-code-verifier` (`CodeVerifierStorage.live`).
    /// `SupabaseClient` makes that storage key `sb-<first label of the host>-auth-token`
    /// when none is set, as here. A test checks the name against supabase-swift itself.
    let codeVerifierKey: String

    /// - Parameters:
    ///   - urlSession: every request goes through it. The default is ephemeral, so no
    ///     response (the user's metadata included) lands in a disk cache.
    ///   - storage: where supabase-swift keeps the auth session.
    ///   - webSession: the browser sheet for Google and GitHub sign-in. Nil turns them off.
    public convenience init(
        configuration: SupabaseConfiguration,
        urlSession: URLSession = SupabaseAuthGateway.makeURLSession(),
        storage: any AuthLocalStorage = KeychainLocalStorage(service: "com.yidhan.app.auth"),
        webSession: (any WebAuthenticationSession)? = nil
    ) {
        self.init(configuration: configuration, urlSession: urlSession, storage: storage, notePageSize: SupabaseNotePuller.defaultPageSize, webSession: webSession)
    }

    /// Tests pass a small page size, so a few rows make several pages.
    init(
        configuration: SupabaseConfiguration,
        urlSession: URLSession,
        storage: any AuthLocalStorage,
        notePageSize: Int,
        webSession: (any WebAuthenticationSession)? = nil
    ) {
        self.configuration = configuration
        let storage = SignInStorage(storage, isMissing: SignInStorage.isMissingInKeychain(service: "com.yidhan.app.auth"))
        self.storage = storage
        self.webSession = webSession
        codeVerifierKey = Self.authStorageKey(for: configuration) + "-code-verifier"
        let client = SupabaseClient(
            supabaseURL: configuration.url,
            supabaseKey: configuration.anonKey,
            options: SupabaseClientOptions(
                auth: .init(storage: storage, emitLocalSessionAsInitialSession: true),
                global: .init(session: urlSession)
            )
        )
        self.client = client
        let requests = GatedSession(urlSession, gate: gate)
        self.requests = requests
        let reader = SupabaseMetadataReader(
            client: client,
            baseURL: configuration.url,
            anonKey: configuration.anonKey,
            urlSession: urlSession
        )
        self.reader = reader
        metadataReader = reader
        deletion = SupabaseAccountDeletion(client: client, baseURL: configuration.url, anonKey: configuration.anonKey, urlSession: requests)
        notePuller = SupabaseNotePuller(
            client: client,
            restURL: configuration.url.appending(path: "rest/v1"),
            anonKey: configuration.anonKey,
            urlSession: requests,
            pageSize: notePageSize
        )
    }

    public func metadataStore(
        for userId: LowercaseUUID,
        mayWrite: @escaping @Sendable () async -> Bool
    ) -> (any AccountMetadataStore)? {
        SupabaseMetadataStore(client: client, reader: reader, urlSession: requests, userId: userId, purpose: .vault, mayWrite: mayWrite)
    }

    public func accountSetupStore(
        for userId: LowercaseUUID,
        mayWrite: @escaping @Sendable () async -> Bool
    ) -> (any AccountMetadataStore)? {
        SupabaseMetadataStore(client: client, reader: reader, urlSession: requests, userId: userId, purpose: .setup, mayWrite: mayWrite)
    }

    public func markMetadataMoved(for userId: LowercaseUUID) async {
        guard let session = try? await client.auth.session, LowercaseUUID(session.user.id) == userId else { return }
        // One token for both requests: it decides whose metadata the second one writes. An
        // app from before the table may have written a key since. That one is never written
        // over.
        guard
            let user = try? await ServerReply(requests.data(for: reader.userRequest(accessToken: session.accessToken))).user(),
            user.userId == userId, !MovedMarker.saysSetUp(user.metadata),
            let marker = try? reader.markerRequest(accessToken: session.accessToken)
        else { return }
        _ = try? await requests.data(for: marker)
    }

    public var accountDeletion: (any AccountDeletionGateway)? { deletion }

    /// The account export's server read (173-2). Read-only, for any signed-in account.
    public var accountExport: (any AccountExportReader)? {
        SupabaseAccountExportReader(client: client, restURL: configuration.url.appending(path: "rest/v1"), anonKey: configuration.anonKey, urlSession: requests)
    }

    public var requestGate: RequestGate? { gate }

    /// Reads `schema_version.min_ios_version` in a separate fail-open request so setup
    /// and background unlock follow-ups can enforce the floor before `NoteSyncSession`
    /// exists. Never throws; a missing column (`42703`) fails open.
    public func readMinIosVersion() async -> ClientVersionRead {
        guard let session = try? await client.auth.session else { return .threw }
        var components = URLComponents(url: configuration.url.appending(path: "rest/v1/schema_version"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "select", value: "min_ios_version")]
        guard let url = components?.url else { return .threw }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("public", forHTTPHeaderField: "Accept-Profile")
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await requests.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .threw }
            if http.statusCode >= 400 {
                let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                return .failed(code: body?["code"] as? String, message: body?["message"] as? String)
            }
            return SupabaseNoteWriteServer.parseMinIosVersion(data)
        } catch let error as URLError {
            if error.code == .notConnectedToInternet || error.code == .networkConnectionLost || error.code == .dataNotAllowed {
                return .offline
            }
            return .threw
        } catch {
            return .threw
        }
    }

    /// Ephemeral, so nothing lands in a disk cache. An unlock without a connection waits
    /// for a server that never answers, so the system's 60 seconds are cut to 30.
    public static func makeURLSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }

    public func restoreSession() async throws -> SignedInUser? {
        // A verifier left by a flow the app never finished (a crash or a force-quit with
        // the sheet up) has no use. No flow runs at launch.
        clearCodeVerifier()
        guard let stored = client.auth.currentSession else {
            if storage.isUnreadable(key: Self.authStorageKey(for: configuration)) { throw AuthGatewayError.storedSignInUnreadable }
            return nil
        }
        do {
            // Refreshes when the access token has expired.
            let session = try await client.auth.session
            return SignedInUser(id: LowercaseUUID(session.user.id))
        } catch {
            if Self.classify(error) == .sessionRejected {
                // supabase-swift has already removed the refused session.
                throw AuthGatewayError.sessionRejected
            }
            // Offline, rate-limited, a timeout or a server error: keep the session and
            // show the unlock screen. Unlocking reads again and says what went wrong.
            return SignedInUser(id: LowercaseUUID(stored.user.id))
        }
    }

    public func signIn(email: String, password: String) async throws -> SignedInUser {
        // An OAuth flow ended by a sign-out may still be finishing its exchange. Let it
        // finish and remove its session first, so it cannot land over this one.
        await oauthFlows.untilIdle()
        do {
            let session = try await client.auth.signIn(email: email, password: password)
            return SignedInUser(id: LowercaseUUID(session.user.id))
        } catch {
            throw Self.classifySignIn(error)
        }
    }

    /// Google or GitHub, with PKCE (supabase-swift's default flow type).
    ///
    /// 1. `getOAuthSignInURL` builds the authorize URL and stores a new verifier. No
    ///    request is sent; the URL opens in the sheet.
    /// 2. The sheet returns the URL the flow ended on. A cancel throws `.cancelled`.
    /// 3. Only the exact auth callback with one code, for this flow, still running, is
    ///    exchanged: one `POST /auth/v1/token?grant_type=pkce`. A code is exchanged once
    ///    per launch at most, whatever the sheet returns.
    /// Every way out except a finished exchange removes the verifier.
    public func signIn(with provider: OAuthProvider) async throws -> SignedInUser {
        guard let webSession else { throw OAuthSignInError.notOffered }
        let flow = try await oauthFlows.begin()
        defer { oauthFlows.end(flow) }

        let authorizeURL: URL
        do {
            authorizeURL = try client.auth.getOAuthSignInURL(provider: provider.supabaseProvider, redirectTo: OAuthCallback.url)
        } catch {
            clearCodeVerifier()
            throw OAuthSignInError.webSessionFailed
        }

        await beforeSheet?()
        let callbackURL: URL
        do {
            callbackURL = try await Self.openSheet(webSession, url: authorizeURL, flow: flow, flows: oauthFlows)
        } catch {
            clearCodeVerifier()
            guard oauthFlows.isActive(flow) else { throw OAuthSignInError.interrupted }
            throw (error as? WebAuthenticationError) == .cancelled ? OAuthSignInError.cancelled : OAuthSignInError.webSessionFailed
        }
        guard oauthFlows.isActive(flow) else {
            clearCodeVerifier()
            throw OAuthSignInError.interrupted
        }

        let code: String
        switch OAuthCallback.parse(callbackURL) {
        case .code(let found):
            code = found
        case .providerError:
            clearCodeVerifier()
            throw OAuthSignInError.providerError
        case .noCode:
            clearCodeVerifier()
            throw OAuthSignInError.noCode
        case .notTheCallback:
            clearCodeVerifier()
            throw OAuthSignInError.notTheCallback
        }
        guard oauthFlows.claim(code: code) else {
            clearCodeVerifier()
            throw OAuthSignInError.codeAlreadyUsed
        }

        let session: Session
        do {
            session = try await client.auth.exchangeCodeForSession(authCode: code)
        } catch {
            clearCodeVerifier()
            throw Self.classifySignIn(error)
        }
        guard oauthFlows.isActive(flow) else {
            // A sign-out ended the flow while the code was out. Remove the session this
            // exchange stored, if it is still the stored one, and end it on the server.
            if client.auth.currentSession?.accessToken == session.accessToken {
                try? await client.auth.signOut(scope: .local)
            }
            throw OAuthSignInError.interrupted
        }
        return SignedInUser(id: LowercaseUUID(session.user.id))
    }

    /// Checks the flow and opens the sheet in one main-actor step. `cancelOAuthSignIn`
    /// runs on the main actor too, so a cancel lands either before the check (no sheet
    /// opens) or after the sheet started (the cancel closes it). It cannot fall between.
    @MainActor
    private static func openSheet(_ webSession: any WebAuthenticationSession, url: URL, flow: UUID, flows: OAuthFlows) async throws -> URL {
        guard flows.isActive(flow) else { throw OAuthSignInError.interrupted }
        return try await webSession.authenticate(url: url, callbackScheme: OAuthCallback.scheme)
    }

    @MainActor public func cancelOAuthSignIn() {
        guard oauthFlows.cancel() else { return }
        webSession?.cancel()
    }

    private func clearCodeVerifier() {
        try? storage.remove(key: codeVerifierKey)
    }

    /// supabase-swift's default auth storage key for this project.
    static func authStorageKey(for configuration: SupabaseConfiguration) -> String {
        let label = configuration.url.host()?.split(separator: ".").first.map(String.init) ?? ""
        return "sb-\(label)-auth-token"
    }

    /// The web calls `supabase.auth.signOut()` with its default scope, which ends every
    /// session of the account. This does the same. supabase-swift clears the stored
    /// session before it sends the request, so a failed request still signs this device
    /// out.
    public func signOut() async {
        // `AppSession` ends any running flow before it signs out, so a verifier still
        // stored belongs to no one.
        clearCodeVerifier()
        try? await client.auth.signOut()
    }

    // MARK: Error mapping

    /// The request ended before any HTTP status came back: DNS, connect, TLS, a timeout, a
    /// dropped answer. An answer that could not be used is an answer, and a cancelled
    /// request is neither (`client-contract.md`, "The copy of the key records").
    static func isNetwork(_ error: any Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return !answeredOrNotSent.contains { $0.rawValue == nsError.code }
    }

    private static let answeredOrNotSent: [URLError.Code] = [
        .cancelled, .userCancelledAuthentication, .userAuthenticationRequired, .badURL, .unsupportedURL,
        .badServerResponse, .cannotDecodeRawData, .cannotDecodeContentData, .cannotParseResponse, .zeroByteResource,
        .httpTooManyRedirects, .redirectToNonExistentLocation, .dataLengthExceedsMaximum,
    ]

    static func isCancelled(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == URLError.Code.cancelled.rawValue
    }

    /// Maps an error from getting or refreshing the session.
    ///
    /// Only `sessionMissing` means the session is over. supabase-swift throws it when no
    /// session is stored, and when the server refuses a refresh outright
    /// (`session_not_found`, `session_expired`, `refresh_token_not_found`,
    /// `refresh_token_already_used`, a banned user); in that case it has already removed
    /// that session, and only that one. Everything else, a 408, a 429, a 5xx or another
    /// client error, is passing trouble and must not sign anyone out.
    static func classify(_ error: any Error) -> AuthGatewayError {
        if isNetwork(error) { return .network }
        if let auth = error as? AuthError {
            if case .sessionMissing = auth { return .sessionRejected }
            return .server(message: auth.message)
        }
        return .server(message: "")
    }

    /// Passes the server's message on for `SignInErrorText` to map. Never shown as is.
    static func classifySignIn(_ error: any Error) -> AuthGatewayError {
        if isNetwork(error) { return .network }
        if let auth = error as? AuthError { return .server(message: auth.message) }
        return .server(message: "")
    }
}

/// One read of the account's row in `account_vaults`.
struct VaultRead: Sendable {
    let account: AccountMetadata
    /// Every write names the revision it read. Nil when there is no row: the account is not
    /// set up. It is not in the copy on the phone: every write moves it, so it never says
    /// that the passphrase changed.
    let revision: Int?
}

/// `AccountMetadataReader` over the account's row in `account_vaults`
/// (`client-contract.md`, "The vault table").
///
/// "Not set up" is only ever the server's answer: no row, and nothing in `user_metadata`
/// that says the account has a key. Everything else throws.
///
/// The records are decoded straight into `JSONValue` from the response bytes, so every
/// field and number reaches the vault procedures exactly as stored.
struct SupabaseMetadataReader: AccountMetadataReader {
    let client: SupabaseClient
    let baseURL: URL
    let anonKey: String
    /// Not behind the gate: the gate may wait for this read, and it takes both requests.
    let urlSession: URLSession

    private static let table = "rest/v1/account_vaults"
    private static let columns = URLQueryItem(name: "select", value: "user_id,data,revision")

    func readAccount() async throws -> AccountMetadata {
        try await read().account
    }

    func read() async throws -> VaultRead {
        let userId = LowercaseUUID(try await liveSession().user.id)
        // PostgREST says 401 for a refused token. Its 403 and 404 are about the table.
        let row = try await answer(for: userId, refusals: [401]) {
            request("GET", Self.table, query: [Self.columns, URLQueryItem(name: "user_id", value: "eq.\(userId.value)")], accessToken: $0)
        }.vaultRow()
        if let row {
            guard row.account.userId == userId else { throw VaultProcedureError.accountChanged }
            return row
        }
        // The table shows no row for a new account, and for one that an app from before the
        // table set up. Only the auth server can tell them apart.
        let user = try await answer(for: userId, refusals: [401, 403], userRequest).user()
        guard user.userId == userId else { throw VaultProcedureError.accountChanged }
        guard !MovedMarker.saysSetUp(user.metadata) else { throw AuthGatewayError.keyNotInTable }
        return VaultRead(account: AccountMetadata(userId: userId, metadata: [:]), revision: nil)
    }

    /// The signed-in session, refreshed when its token has run out.
    private func liveSession() async throws -> Session {
        do {
            return try await client.auth.session
        } catch {
            throw Self.failure(error)
        }
    }

    /// The answer to one request of the read, sent with `userId`'s token. `refusals` are the
    /// statuses that refuse the token.
    private func answer(for userId: LowercaseUUID, refusals: Set<Int>, _ request: (String) -> URLRequest) async throws -> ServerReply {
        let session = try await liveSession()
        guard LowercaseUUID(session.user.id) == userId else { throw VaultProcedureError.accountChanged }
        let first = try await send(request(session.accessToken))
        guard refusals.contains(first.status) else { return first }

        // The server refused a token this device thought was live: a clock that runs
        // slow, or a token that expired on the way. Refresh once and try again, but only
        // while the stored session is still the one that failed. A late answer for a
        // user who has since signed out must not touch the next user's session.
        guard client.auth.currentSession?.accessToken == session.accessToken else {
            throw VaultProcedureError.accountChanged
        }
        let refreshed: Session
        do {
            refreshed = try await client.auth.refreshSession(refreshToken: session.refreshToken)
        } catch {
            // A refused refresh comes back as sessionMissing, with that session already
            // removed by supabase-swift. Anything else keeps the session.
            throw Self.failure(error)
        }

        let second = try await send(request(refreshed.accessToken))
        guard refusals.contains(second.status) else { return second }
        // A token minted a moment ago is refused too: the user is gone or banned. Remove
        // the session, if it is still this one.
        if client.auth.currentSession?.accessToken == refreshed.accessToken {
            try? await client.auth.signOut(scope: .local)
        }
        throw AuthGatewayError.sessionRejected
    }

    private func send(_ request: URLRequest) async throws -> ServerReply {
        do {
            return try ServerReply(await urlSession.data(for: request))
        } catch let error as AuthGatewayError {
            throw error
        } catch {
            if SupabaseAuthGateway.isCancelled(error) { throw CancellationError() }
            throw SupabaseAuthGateway.isNetwork(error) ? AuthGatewayError.network : AuthGatewayError.server(message: "")
        }
    }

    /// The token and its refresh are part of the read: no answer to them is no connection.
    private static func failure(_ error: any Error) -> any Error {
        SupabaseAuthGateway.isCancelled(error) ? CancellationError() : SupabaseAuthGateway.classify(error)
    }

    // MARK: Requests

    /// `supabase.auth.getUser()`.
    func userRequest(accessToken: String) -> URLRequest {
        request("GET", "auth/v1/user", accessToken: accessToken)
    }

    /// `supabase.auth.updateUser({ data })`, with the marker for older apps. No key record is
    /// ever written there.
    func markerRequest(accessToken: String) throws -> URLRequest {
        try request("PUT", "auth/v1/user", accessToken: accessToken, body: ["data": .object(MovedMarker.fields)])
    }

    /// The write of `data` as the account's row. With no `revision` it is a setup: an insert
    /// of `data` alone, since a client may send neither the user's id nor a revision. Else an
    /// update of the row that still has `revision`.
    func writeRequest(_ data: [String: JSONValue], for userId: LowercaseUUID, over revision: Int?, accessToken: String) throws -> URLRequest {
        var request = if let revision {
            try request("PATCH", Self.table, query: [
                Self.columns,
                URLQueryItem(name: "user_id", value: "eq.\(userId.value)"),
                URLQueryItem(name: "revision", value: "eq.\(revision)"),
            ], accessToken: accessToken, body: ["data": .object(data), "revision": .integer(revision + 1)])
        } else {
            try request("POST", Self.table, query: [Self.columns], accessToken: accessToken, body: ["data": .object(data)])
        }
        // The row as written comes back, or no row.
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")
        return request
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], accessToken: String, body: [String: JSONValue]) throws -> URLRequest {
        var request = request(method, path, query: query, accessToken: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        return request
    }

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], accessToken: String) -> URLRequest {
        let url = baseURL.appending(path: path)
        var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }
}

/// An answer about the account, from the table or the auth server. The server's own text is
/// never passed on.
struct ServerReply {
    let status: Int
    private let data: Data

    init(_ answer: (Data, URLResponse)) throws {
        guard let http = answer.1 as? HTTPURLResponse else { throw AuthGatewayError.server(message: "") }
        status = http.statusCode
        data = answer.0
    }

    var isSuccess: Bool { (200..<300).contains(status) }

    /// Postgres's code in an error from the table.
    var errorCode: String? { (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue?["code"]?.stringValue }

    /// The row in it, or nil when it holds none. A row without a salt or a revision is an
    /// error, and never a new account.
    func vaultRow() throws -> VaultRead? {
        guard isSuccess, let rows = try? JSONDecoder().decode([JSONValue].self, from: data) else {
            throw AuthGatewayError.server(message: "")
        }
        guard let row = rows.first else { return nil }
        guard
            let userId = row.objectValue?["user_id"]?.stringValue.flatMap({ LowercaseUUID($0) }),
            let records = row.objectValue?["data"]?.objectValue,
            let salt = records["encryption_salt"]?.stringValue, !salt.isEmpty, salt != MovedMarker.salt,
            case .integer(let revision)? = row.objectValue?["revision"]
        else { throw AuthGatewayError.server(message: "") }
        return VaultRead(account: AccountMetadata(userId: userId, metadata: records), revision: revision)
    }

    /// The user and their `user_metadata`.
    func user() throws -> (userId: LowercaseUUID, metadata: [String: JSONValue]) {
        guard
            isSuccess,
            let user = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue,
            let userId = user["id"]?.stringValue.flatMap({ LowercaseUUID($0) })
        else { throw AuthGatewayError.server(message: "") }
        switch user["user_metadata"] {
        case .none, .null?: return (userId, [:])
        case .object(let metadata)?: return (userId, metadata)
        default: throw AuthGatewayError.server(message: "")
        }
    }
}

extension OAuthProvider {
    var supabaseProvider: Provider {
        switch self {
        case .google: .google
        case .github: .github
        }
    }
}

/// The running OAuth flow, and the codes already exchanged.
///
/// A flow is *active* from `begin` until it ends or is cancelled, and *running* until its
/// `signIn(with:)` call returns. A cancelled flow can still be running: its exchange may
/// be on the wire. A new flow, or a password sign-in, waits until no flow is running, so
/// a late exchange can never store its session over the next one.
final class OAuthFlows: @unchecked Sendable {
    private let lock = NSLock()
    private var active: UUID?
    private var running: Set<UUID> = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// Bumped by every cancel. A flow waiting in `begin` that sees it move was cancelled
    /// before it could start.
    private var cancelGeneration = 0
    /// SHA-256 of each code sent for exchange, so the code itself is not kept.
    private var claimedCodes: Set<Data> = []

    private enum BeginState {
        case started(UUID)
        case busy
        case cancelled
        case unwinding
    }

    /// Starts a flow. Throws `.alreadyRunning` when one is active. Waits while a
    /// cancelled one still runs, and throws `.interrupted` if a cancel comes meanwhile.
    func begin() async throws -> UUID {
        let generation = lock.withLock { cancelGeneration }
        while true {
            let state: BeginState = lock.withLock {
                if cancelGeneration != generation { return .cancelled }
                if active != nil { return .busy }
                guard running.isEmpty else { return .unwinding }
                let id = UUID()
                active = id
                running.insert(id)
                return .started(id)
            }
            switch state {
            case .started(let id): return id
            case .busy: throw OAuthSignInError.alreadyRunning
            case .cancelled: throw OAuthSignInError.interrupted
            case .unwinding: await untilIdle()
            }
        }
    }

    /// A flow waits in `begin` for a cancelled one to end. For tests.
    var hasWaitingFlow: Bool { lock.withLock { !idleWaiters.isEmpty } }

    /// Returns once no flow is running.
    func untilIdle() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let idle = lock.withLock {
                if running.isEmpty { return true }
                idleWaiters.append(continuation)
                return false
            }
            if idle { continuation.resume() }
        }
    }

    func isActive(_ id: UUID) -> Bool {
        lock.withLock { active == id }
    }

    /// The flow's call is returning.
    func end(_ id: UUID) {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            running.remove(id)
            if active == id { active = nil }
            guard running.isEmpty else { return [] }
            defer { idleWaiters = [] }
            return idleWaiters
        }
        waiters.forEach { $0.resume() }
    }

    /// Ends whatever flow is active, and any flow still waiting to begin. True if one
    /// was active.
    func cancel() -> Bool {
        lock.withLock {
            cancelGeneration += 1
            defer { active = nil }
            return active != nil
        }
    }

    /// True the first time a code is seen, false after.
    func claim(code: String) -> Bool {
        let digest = Data(SHA256.hash(data: Data(code.utf8)))
        return lock.withLock { claimedCodes.insert(digest).inserted }
    }
}
