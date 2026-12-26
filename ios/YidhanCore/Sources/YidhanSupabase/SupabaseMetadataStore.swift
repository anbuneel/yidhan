import Foundation
import Supabase
import YidhanCore

/// Why the store refused a write before sending it. Nothing was written.
enum MetadataStoreRefusal: Error, Equatable, Sendable {
    /// The patch names a field no vault procedure in this build writes.
    case fieldNotWritable
    /// The procedure did not read the account through this store before writing.
    case noReadBeforeWrite
    /// The patch would drop a field of the stored vault that this build does not know.
    case unknownFieldDropped
    /// The vault in the patch does not read as a complete vault.
    case incompleteVault
}

/// `AccountMetadataStore` over the auth server. Reads are `SupabaseMetadataReader`'s
/// fresh `GET /auth/v1/user`. The one write is `PUT /auth/v1/user` with
/// `{"data": patch}`, the request `supabase.auth.updateUser({ data })` sends on the web.
///
/// The vault procedures in `YidhanCore` already read fresh, compare and read back. This
/// store checks the same rules again at the wire, so a procedure bug cannot reach the
/// server. Each rule is named where it is enforced (plan, "Metadata writes"):
///
/// 1. Read fresh before a write.
/// 2. Compare what is expected.
/// 3. Write only the fields the procedure names.
/// 4. Read back and confirm.
/// 5. Never write over a value this build cannot read, and keep every field it does not
///    know.
///
/// Make one store per procedure run. A store serves one user: a read that returns
/// anyone else throws `accountChanged`.
actor SupabaseMetadataStore: AccountMetadataStore {
    /// The top-level fields the migration, the key-check upgrade and the re-wrap write.
    static let writableFields: Set<String> = [
        "vault",
        "encryption_key_check",
        "encryption_key_check_iv",
        "encryption_key_check_version",
    ]

    /// New account setup (169-5) also writes the legacy salt and the encryption version.
    /// Only a setup store may: a migration or a re-wrap that named them would be refused.
    static let setupFields: Set<String> = writableFields.union(["encryption_salt", "encryption_version"])

    /// What this store's procedure may write.
    enum Purpose: Sendable {
        /// The migration, the key-check upgrade and the re-wrap: `writableFields`.
        case vault
        /// New account setup: `setupFields`, into an account with no `encryption_salt`
        /// and no vault.
        case setup

        var fields: Set<String> {
            switch self {
            case .vault: SupabaseMetadataStore.writableFields
            case .setup: SupabaseMetadataStore.setupFields
            }
        }
    }

    /// The `vault` fields this build reads (`VaultMetadata`, `RecoveryWrapMetadata`).
    static let knownVaultFields: Set<String> = [
        "version", "wrapVersion", "kekSalt", "wrappedKey", "wrapIv",
        "keyCheck", "keyCheckIv", "keyCheckVersion", "migratedAt", "recoveryWrap",
    ]

    private let client: SupabaseClient
    private let reader: SupabaseMetadataReader
    private let userURL: URL
    private let anonKey: String
    private let urlSession: GatedSession
    private let userId: LowercaseUUID
    private let mayWrite: @Sendable () async -> Bool
    private let purpose: Purpose
    /// The account as this store last returned it to the procedure: what the procedure
    /// decided from. One read allows one write.
    private var decidedFrom: AccountMetadata?

    init(
        client: SupabaseClient,
        reader: SupabaseMetadataReader,
        userURL: URL,
        anonKey: String,
        urlSession: GatedSession,
        userId: LowercaseUUID,
        purpose: Purpose = .vault,
        mayWrite: @escaping @Sendable () async -> Bool
    ) {
        self.client = client
        self.reader = reader
        self.userURL = userURL
        self.anonKey = anonKey
        self.urlSession = urlSession
        self.userId = userId
        self.mayWrite = mayWrite
        self.purpose = purpose
    }

    func readAccount() async throws -> AccountMetadata {
        let account = try await freshRead()
        decidedFrom = account
        return account
    }

    func writeMetadata(_ patch: [String: JSONValue]) async throws {
        // Rule 3: only the fields a vault procedure names, and at least one.
        guard !patch.isEmpty, patch.keys.allSatisfy(purpose.fields.contains) else {
            throw MetadataStoreRefusal.fieldNotWritable
        }
        // Rule 1: the procedure read through this store, so its decision rests on a
        // fresh read and not on a cached session.
        guard let expected = decidedFrom else { throw MetadataStoreRefusal.noReadBeforeWrite }
        decidedFrom = nil

        // Rule 1 again, at the wire: read fresh immediately before the write.
        let fresh = try await freshRead()
        // Setup writes only into an account that has never been set up. Checked before
        // rule 2, so a salt or a vault from another device always reads as "set up
        // elsewhere"; `changedElsewhere` from setup then means a setup field changed on
        // an account that is still not set up, and a retry reads again.
        if purpose == .setup {
            guard
                fresh.metadata["encryption_salt"]?.isTruthy != true,
                case .absent = VaultMetadata.read(fresh.metadata["vault"])
            else {
                throw VaultProcedureError.alreadySetUp
            }
        }
        // Rule 2: every field the patch replaces is still what the procedure saw. If
        // another device changed one, stop.
        for key in patch.keys where !Self.storedEqual(fresh.metadata[key], expected.metadata[key]) {
            throw VaultProcedureError.changedElsewhere
        }
        // Rule 5: nothing this build cannot read is replaced, and nothing it does not
        // know is dropped.
        try Self.checkKeepsWhatItCannotRead(patch: patch, stored: fresh.metadata)

        let session = try await writingSession()
        // A lock, an auto-lock or a sign-out since the procedure started: stop. Nothing
        // is awaited between this check and sending the write.
        guard !Task.isCancelled, await mayWrite() else { throw VaultProcedureError.discarded }
        try await send(patch, session: session)

        // Rule 4: read back and confirm the server holds exactly what was sent. The
        // write may have landed, so a read that fails here is "not confirmed", never
        // "nothing changed".
        let after: AccountMetadata
        do {
            after = try await freshRead()
        } catch AuthGatewayError.sessionRejected {
            throw AuthGatewayError.sessionRejected
        } catch {
            throw VaultProcedureError.notPersisted
        }
        for (key, value) in patch where !Self.storedEqual(after.metadata[key], value) {
            throw VaultProcedureError.notPersisted
        }
    }

    // MARK: Rules

    /// Rule 5 for the `vault` field. The server replaces a top-level key whole, so the
    /// patch's vault must carry every stored field this build does not know, and must
    /// leave alone a vault or recovery wrap it cannot read.
    static func checkKeepsWhatItCannotRead(patch: [String: JSONValue], stored: [String: JSONValue]) throws {
        guard let next = patch["vault"] else { return }
        guard case .valid = VaultMetadata.read(next), let nextObject = next.objectValue else {
            throw MetadataStoreRefusal.incompleteVault
        }
        switch VaultMetadata.read(stored["vault"]) {
        case .absent:
            return
        case .unsupported, .malformed:
            throw VaultProcedureError.unreadableStoredValue
        case .valid:
            guard let storedObject = stored["vault"]?.objectValue else { throw VaultProcedureError.unreadableStoredValue }
            switch RecoveryWrapMetadata.read(storedObject["recoveryWrap"]) {
            case .unsupported, .malformed:
                guard storedEqual(nextObject["recoveryWrap"], storedObject["recoveryWrap"]) else {
                    throw VaultProcedureError.unreadableStoredValue
                }
            case .absent, .valid:
                break
            }
            for (key, value) in storedObject where !knownVaultFields.contains(key) {
                guard storedEqual(nextObject[key], value) else { throw MetadataStoreRefusal.unknownFieldDropped }
            }
        }
    }

    /// Equality as stored: strings byte for byte (Swift's `==` would call a composed and
    /// a decomposed spelling equal), and a number equal to itself whether it decoded as
    /// an integer or a double. An absent value equals only an absent value.
    static func storedEqual(_ lhs: JSONValue?, _ rhs: JSONValue?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case (.none, _), (_, .none):
            return false
        case (.string(let a)?, .string(let b)?):
            return a.utf8.elementsEqual(b.utf8)
        case (.integer(let a)?, .integer(let b)?):
            return a == b
        case (.double(let a)?, .double(let b)?):
            return a == b
        case (.integer(let a)?, .double(let b)?), (.double(let b)?, .integer(let a)?):
            return Double(a) == b && Int(exactly: b) == a
        case (.array(let a)?, .array(let b)?):
            return a.count == b.count && zip(a, b).allSatisfy { storedEqual($0, $1) }
        case (.object(let a)?, .object(let b)?):
            return a.count == b.count && a.allSatisfy { key, value in b[key].map { storedEqual(value, $0) } ?? false }
        case (.null?, .null?):
            return true
        case (.bool(let a)?, .bool(let b)?):
            return a == b
        default:
            return false
        }
    }

    // MARK: Wire

    private func freshRead() async throws -> AccountMetadata {
        let account = try await reader.readAccount()
        guard account.userId == userId else { throw VaultProcedureError.accountChanged }
        return account
    }

    /// The session whose token the write goes out with. The token decides which
    /// account the server writes to, so it must be this user's.
    private func writingSession() async throws -> Session {
        let session: Session
        do {
            session = try await client.auth.session
        } catch {
            throw SupabaseAuthGateway.classify(error)
        }
        guard LowercaseUUID(session.user.id) == userId else { throw VaultProcedureError.accountChanged }
        return session
    }

    /// `PUT /auth/v1/user` with `{"data": patch}`. Sent once, never retried here: a
    /// procedure that retries reads fresh first and recognises a write that landed.
    private func send(_ patch: [String: JSONValue], session: Session) async throws {

        var request = URLRequest(url: userURL)
        request.httpMethod = "PUT"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Rule 3: the body is the patch and nothing else.
        request.httpBody = try JSONEncoder().encode(JSONValue.object(["data": .object(patch)]))

        let status: Int
        do {
            let (_, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw AuthGatewayError.server(message: "") }
            status = http.statusCode
        } catch {
            // The request may have reached the server and only the answer was lost, so
            // this is not "nothing changed". A retry reads fresh and recognises a write
            // that landed.
            throw VaultProcedureError.notPersisted
        }
        // The server's text is never passed on: the screen shows the web's copy.
        guard (200..<300).contains(status) else { throw AuthGatewayError.server(message: "") }
    }
}
