import Foundation
import Supabase
import YidhanCore

/// `AuthGateway` over supabase-swift: email and password sign-in, sign-out, session
/// restore, a fresh read of the user's metadata, the library pull, and `metadataStore`
/// for the vault procedures. That store is the only write: there is no table write and
/// no RPC call, and the library pull only reads.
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
    private let urlSession: URLSession
    private let reader: SupabaseMetadataReader

    /// - Parameters:
    ///   - urlSession: every request goes through it. The default is ephemeral, so no
    ///     response (the user's metadata included) lands in a disk cache.
    ///   - storage: where supabase-swift keeps the auth session.
    public convenience init(
        configuration: SupabaseConfiguration,
        urlSession: URLSession = URLSession(configuration: .ephemeral),
        storage: any AuthLocalStorage = KeychainLocalStorage(service: "com.yidhan.app.auth")
    ) {
        self.init(configuration: configuration, urlSession: urlSession, storage: storage, notePageSize: SupabaseNotePuller.defaultPageSize)
    }

    /// Tests pass a small page size, so a few rows make several pages.
    init(
        configuration: SupabaseConfiguration,
        urlSession: URLSession,
        storage: any AuthLocalStorage,
        notePageSize: Int
    ) {
        self.configuration = configuration
        let client = SupabaseClient(
            supabaseURL: configuration.url,
            supabaseKey: configuration.anonKey,
            options: SupabaseClientOptions(
                auth: .init(storage: storage, emitLocalSessionAsInitialSession: true),
                global: .init(session: urlSession)
            )
        )
        self.client = client
        self.urlSession = urlSession
        let reader = SupabaseMetadataReader(
            client: client,
            userURL: configuration.url.appending(path: "auth/v1/user"),
            anonKey: configuration.anonKey,
            urlSession: urlSession
        )
        self.reader = reader
        metadataReader = reader
        notePuller = SupabaseNotePuller(
            client: client,
            restURL: configuration.url.appending(path: "rest/v1"),
            anonKey: configuration.anonKey,
            urlSession: urlSession,
            pageSize: notePageSize
        )
    }

    public func metadataStore(
        for userId: LowercaseUUID,
        mayWrite: @escaping @Sendable () async -> Bool
    ) -> (any AccountMetadataStore)? {
        SupabaseMetadataStore(
            client: client,
            reader: reader,
            userURL: reader.userURL,
            anonKey: configuration.anonKey,
            urlSession: urlSession,
            userId: userId,
            mayWrite: mayWrite
        )
    }

    public func restoreSession() async throws -> SignedInUser? {
        guard let stored = client.auth.currentSession else { return nil }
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
        do {
            let session = try await client.auth.signIn(email: email, password: password)
            return SignedInUser(id: LowercaseUUID(session.user.id))
        } catch {
            throw Self.classifySignIn(error)
        }
    }

    /// The web calls `supabase.auth.signOut()` with its default scope, which ends every
    /// session of the account. This does the same. supabase-swift clears the stored
    /// session before it sends the request, so a failed request still signs this device
    /// out.
    public func signOut() async {
        try? await client.auth.signOut()
    }

    // MARK: Error mapping

    static func isNetwork(_ error: any Error) -> Bool {
        if error is URLError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain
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

/// `AccountMetadataReader` over the auth server: a fresh `GET /auth/v1/user` on every
/// call, the same request as `supabase.auth.getUser()` on the web.
///
/// `user_metadata` is decoded straight into `JSONValue` from the response bytes, not
/// through supabase-swift's `User` and `AnyJSON`, so every field and number reaches the
/// vault procedures exactly as stored.
struct SupabaseMetadataReader: AccountMetadataReader {
    let client: SupabaseClient
    let userURL: URL
    let anonKey: String
    let urlSession: URLSession

    private struct UserResponse: Decodable {
        let id: String
        let userMetadata: JSONValue?

        enum CodingKeys: String, CodingKey {
            case id
            case userMetadata = "user_metadata"
        }
    }

    func readAccount() async throws -> AccountMetadata {
        let session: Session
        do {
            session = try await client.auth.session
        } catch {
            throw SupabaseAuthGateway.classify(error)
        }

        let first = try await fetchUser(accessToken: session.accessToken)
        guard first.isRefused else { return try first.account() }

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
            throw SupabaseAuthGateway.classify(error)
        }

        let second = try await fetchUser(accessToken: refreshed.accessToken)
        guard second.isRefused else { return try second.account() }
        // A token minted a moment ago is refused too: the user is gone or banned. Remove
        // the session, if it is still this one.
        if client.auth.currentSession?.accessToken == refreshed.accessToken {
            try? await client.auth.signOut(scope: .local)
        }
        throw AuthGatewayError.sessionRejected
    }

    private struct UserReply {
        let status: Int
        let data: Data

        /// 401 or 403: the server refused the token.
        var isRefused: Bool { status == 401 || status == 403 }

        func account() throws -> AccountMetadata {
            guard (200..<300).contains(status) else { throw AuthGatewayError.server(message: "") }
            guard
                let user = try? JSONDecoder().decode(UserResponse.self, from: data),
                let userId = LowercaseUUID(user.id)
            else {
                throw AuthGatewayError.server(message: "")
            }
            let metadata: [String: JSONValue]
            switch user.userMetadata {
            case .none, .null?: metadata = [:]
            case .object(let object)?: metadata = object
            default: throw AuthGatewayError.server(message: "")
            }
            return AccountMetadata(userId: userId, metadata: metadata)
        }
    }

    private func fetchUser(accessToken: String) async throws -> UserReply {
        var request = URLRequest(url: userURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AuthGatewayError.server(message: "") }
            return UserReply(status: http.statusCode, data: data)
        } catch let error as AuthGatewayError {
            throw error
        } catch {
            throw SupabaseAuthGateway.isNetwork(error) ? AuthGatewayError.network : AuthGatewayError.server(message: "")
        }
    }
}
