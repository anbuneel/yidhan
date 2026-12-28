import Foundation

/// The signed-in account, as far as the session needs it.
public struct SignedInUser: Sendable, Equatable {
    public let id: LowercaseUUID

    public init(id: LowercaseUUID) {
        self.id = id
    }
}

/// Why an auth call failed. The server's own text travels in `.server` only so it can be
/// mapped to the web's wording (`SignInErrorText`); it is never shown or logged as is.
public enum AuthGatewayError: Error, Equatable, Sendable {
    /// The server refused the session: a refresh token it no longer accepts, or a read
    /// refused even after a fresh refresh. That session is already cleared. A rate limit
    /// or a timeout is never this.
    case sessionRejected
    /// No answer: no connection, a timeout, or a response that never arrived. Any HTTP
    /// status is an answer, and a cancelled request is neither.
    case network
    /// The server answered with an error.
    case server(message: String)
    /// The stored sign-in could not be read. That is not a sign-out: it may be there still.
    case storedSignInUnreadable
    /// The server answered, and the account has no row in `account_vaults`, but its
    /// `user_metadata` says that it has a key. Not a new account: never offer setup. Not
    /// "no connection" either: never use the copy on this phone in its place.
    case keyNotInTable
}

/// What the app needs from the auth backend. It writes in two ways only: the metadata
/// stores, for the vault procedures and account setup, and `accountDeletion`, for the
/// deletion request and its cancel (169-5). No table writes. `YidhanSupabase` implements
/// it over supabase-swift; tests implement it with fakes.
public protocol AuthGateway: Sendable {
    /// The stored session's user, or nil when none is stored.
    ///
    /// Refreshes the session when it has expired. A refresh the server refuses clears
    /// the session and throws `.sessionRejected`. Anything passing (no connection, a
    /// timeout, a rate limit, a server error) keeps the session and returns its user, so
    /// the app can show the unlock screen; unlocking asks the server anyway. Throws
    /// `.storedSignInUnreadable` when the stored session cannot be read.
    func restoreSession() async throws -> SignedInUser?

    /// Email and password sign-in (`signInWithPassword` on the web).
    func signIn(email: String, password: String) async throws -> SignedInUser

    /// Google or GitHub sign-in (`signInWithOAuth` on the web), with PKCE, in a browser
    /// sheet. One flow at a time: a second call while one runs throws
    /// `OAuthSignInError.alreadyRunning` and opens nothing. Only the auth callback, for
    /// the flow this call started, is exchanged, and only once. Like password sign-in it
    /// signs in; it never unlocks anything and never writes to the account.
    func signIn(with provider: OAuthProvider) async throws -> SignedInUser

    /// Ends the running OAuth flow, if any: closes the sheet, and a result that arrives
    /// afterwards is dropped, with any session it made removed. Safe to call any time.
    /// On the main actor, so the sheet it closes is the one running now.
    @MainActor func cancelOAuthSignIn()

    /// Clears the stored session, then asks the server to end it. Never throws: a failed
    /// request still leaves this device signed out.
    func signOut() async

    /// Reads the signed-in account's key records fresh from the server on every call.
    var metadataReader: any AccountMetadataReader { get }

    /// Reads the library (166-2). Read-only, like the rest of this protocol. Nil when
    /// the backend cannot pull, as in tests that do not need notes.
    var notePuller: (any NotePuller)? { get }

    /// A store that may write the account's key records for one vault procedure run, for `userId`
    /// only. It asks `mayWrite` immediately before it sends the write, and sends nothing
    /// if the answer is no. Nil when this gateway cannot write.
    func metadataStore(
        for userId: LowercaseUUID,
        mayWrite: @escaping @Sendable () async -> Bool
    ) -> (any AccountMetadataStore)?

    /// A store for one new-account setup (`AccountSetup.commit`), for `userId` only. It
    /// may also write `encryption_salt` and `encryption_version`, which no other store
    /// writes, and only as the account's first row. Like `metadataStore` it asks `mayWrite`
    /// immediately before it sends. Nil when this gateway cannot set an account up.
    func accountSetupStore(
        for userId: LowercaseUUID,
        mayWrite: @escaping @Sendable () async -> Bool
    ) -> (any AccountMetadataStore)?

    /// Leaves `MovedMarker` in `userId`'s `user_metadata`, if it holds no key field there.
    /// An app from before the table then never takes the account for a new one and makes a
    /// second key.
    ///
    /// Call it only once the account's row is stored: the database refuses to set up an
    /// account that has a salt there. Never throws. The next passphrase unlock calls it
    /// again.
    func markMetadataMoved(for userId: LowercaseUUID) async

    /// The deletion status, the re-auth, the request and the cancel (169-5). Nil when
    /// this gateway has none.
    var accountDeletion: (any AccountDeletionGateway)? { get }

    /// What the account export reads from the server (173-2). Read-only. Nil when this
    /// gateway has none.
    var accountExport: (any AccountExportReader)? { get }

    /// The gate every request goes through except the token calls, the read of the account
    /// and the server sign-out. Nil when this gateway sends nothing, as in most tests.
    var requestGate: RequestGate? { get }

    /// Reads `schema_version.min_ios_version` in a fail-open request separate from
    /// `schema_version.version`.
    func readMinIosVersion() async -> ClientVersionRead
}

extension AuthGateway {
    /// A gateway that does not say otherwise cannot write.
    public func metadataStore(
        for userId: LowercaseUUID,
        mayWrite: @escaping @Sendable () async -> Bool
    ) -> (any AccountMetadataStore)? {
        nil
    }

    public var notePuller: (any NotePuller)? { nil }

    /// A gateway that does not say otherwise cannot set an account up.
    public func accountSetupStore(
        for userId: LowercaseUUID,
        mayWrite: @escaping @Sendable () async -> Bool
    ) -> (any AccountMetadataStore)? {
        nil
    }

    /// A gateway that does not say otherwise leaves no marker.
    public func markMetadataMoved(for userId: LowercaseUUID) async {}

    public var accountDeletion: (any AccountDeletionGateway)? { nil }

    public var accountExport: (any AccountExportReader)? { nil }

    public var requestGate: RequestGate? { nil }

    /// A gateway that does not say otherwise has no OAuth sign-in.
    public func signIn(with provider: OAuthProvider) async throws -> SignedInUser {
        throw OAuthSignInError.notOffered
    }

    @MainActor public func cancelOAuthSignIn() {}

    /// A gateway that does not say otherwise fails open on the minimum client version check.
    public func readMinIosVersion() async -> ClientVersionRead { .threw }
}
