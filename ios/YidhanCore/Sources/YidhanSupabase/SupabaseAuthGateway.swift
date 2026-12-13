import Foundation
import Supabase
import YidhanCore

/// `AuthGateway` over supabase-swift: email and password sign-in, sign-out, session
/// restore, and a fresh read of the user's metadata. Nothing here can write: there is no
/// `update(user:)`, no table write and no RPC call.
///
/// The auth session (access and refresh token) is kept by supabase-swift in its storage,
/// the Keychain by default, so a launch can restore it. That is the sign-in, not the
/// vault: the vault keys never leave `VaultKeyHolder`.
public final class SupabaseAuthGateway: AuthGateway {
    public let client: SupabaseClient
    public let metadataReader: any AccountMetadataReader

    private let configuration: SupabaseConfiguration

    /// - Parameters:
    ///   - urlSession: every request goes through it. The default is ephemeral, so no
    ///     response (the user's metadata included) lands in a disk cache.
    ///   - storage: where supabase-swift keeps the auth session.
    public init(
        configuration: SupabaseConfiguration,
        urlSession: URLSession = URLSession(configuration: .ephemeral),
        storage: any AuthLocalStorage = KeychainLocalStorage(service: "com.yidhan.app.auth")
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
        metadataReader = SupabaseMetadataReader(
            client: client,
            userURL: configuration.url.appending(path: "auth/v1/user"),
            anonKey: configuration.anonKey,
            urlSession: urlSession
        )
    }

    public func restoreSession() async throws -> SignedInUser? {
        guard let stored = client.auth.currentSession else { return nil }
        do {
            // Refreshes when the access token has expired.
            let session = try await client.auth.session
            return SignedInUser(id: LowercaseUUID(session.user.id))
        } catch {
            switch Self.classifyRestore(error) {
            case .network:
                return SignedInUser(id: LowercaseUUID(stored.user.id))
            case .sessionRejected:
                await clearLocalSession()
                throw AuthGatewayError.sessionRejected
            case .server(let message):
                throw AuthGatewayError.server(message: message)
            }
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

    private func clearLocalSession() async {
        try? await client.auth.signOut(scope: .local)
    }

    // MARK: Error mapping

    static func isNetwork(_ error: any Error) -> Bool {
        if error is URLError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain
    }

    /// A refresh the server refuses means the session is over. A 5xx is not that.
    static func classifyRestore(_ error: any Error) -> AuthGatewayError {
        if isNetwork(error) { return .network }
        if let auth = error as? AuthError {
            switch auth {
            case .sessionMissing:
                return .sessionRejected
            case .api(let message, _, _, let response):
                return (400..<500).contains(response.statusCode) ? .sessionRejected : .server(message: message)
            default:
                return .sessionRejected
            }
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
        let accessToken: String
        do {
            accessToken = try await client.auth.session.accessToken
        } catch {
            let mapped = SupabaseAuthGateway.classifyRestore(error)
            if mapped == .sessionRejected { await clearLocalSession() }
            throw mapped
        }

        var request = URLRequest(url: userURL)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await urlSession.data(for: request)
        } catch {
            throw SupabaseAuthGateway.isNetwork(error) ? AuthGatewayError.network : AuthGatewayError.server(message: "")
        }
        guard let http = response as? HTTPURLResponse else { throw AuthGatewayError.server(message: "") }
        if http.statusCode == 401 || http.statusCode == 403 {
            await clearLocalSession()
            throw AuthGatewayError.sessionRejected
        }
        guard (200..<300).contains(http.statusCode) else { throw AuthGatewayError.server(message: "") }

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

    private func clearLocalSession() async {
        try? await client.auth.signOut(scope: .local)
    }
}
