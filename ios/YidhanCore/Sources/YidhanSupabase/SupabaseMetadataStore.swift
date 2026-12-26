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

/// `AccountMetadataStore` over the account's row in `account_vaults`
/// (`supabase/migrations/add_account_vaults.sql`).
///
/// An update names the revision it read, so the database changes nothing when another device
/// wrote first. A setup is an insert, and the table takes one row for each account. **Never an
/// upsert, and never a blind retry:** either would write over the other device.
///
/// The vault procedures in `YidhanCore` already read fresh, compare and read back. This store
/// checks their rules again before it sends, so a procedure bug cannot reach the server
/// (`client-contract.md`, "Metadata writes"):
///
/// 1. One read allows one write.
/// 2. Write only the fields the procedure names, and send the rest of the row as it was read.
/// 3. Never write over a value this build cannot read, and keep every field it does not know.
/// 4. When no row changed, read again: it is this device's own write, which landed and lost
///    its answer, or another device's.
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
        /// New account setup: `setupFields`, as the account's first row.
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

    /// A row is there already, or `user_metadata` says that the account has a key.
    private static let hasAKey: Set<String> = ["23505", "23514"]

    private let client: SupabaseClient
    private let reader: SupabaseMetadataReader
    private let urlSession: GatedSession
    private let userId: LowercaseUUID
    private let purpose: Purpose
    private let mayWrite: @Sendable () async -> Bool
    /// What the procedure decided from: its last read.
    private var decidedFrom: VaultRead?

    init(
        client: SupabaseClient,
        reader: SupabaseMetadataReader,
        urlSession: GatedSession,
        userId: LowercaseUUID,
        purpose: Purpose,
        mayWrite: @escaping @Sendable () async -> Bool
    ) {
        self.client = client
        self.reader = reader
        self.urlSession = urlSession
        self.userId = userId
        self.purpose = purpose
        self.mayWrite = mayWrite
    }

    func readAccount() async throws -> AccountMetadata {
        let read = try await freshRead()
        decidedFrom = read
        return read.account
    }

    func writeMetadata(_ patch: [String: JSONValue]) async throws {
        guard !patch.isEmpty, patch.keys.allSatisfy(purpose.fields.contains) else {
            throw MetadataStoreRefusal.fieldNotWritable
        }
        guard let base = decidedFrom else { throw MetadataStoreRefusal.noReadBeforeWrite }
        decidedFrom = nil
        switch purpose {
        case .setup: guard base.revision == nil else { throw VaultProcedureError.alreadySetUp }
        case .vault: guard base.revision != nil else { throw VaultProcedureError.notReady }
        }
        try Self.checkKeepsWhatItCannotRead(patch: patch, stored: base.account.metadata)

        let session = try await writingSession()
        let data = base.account.metadata.merging(patch) { _, new in new }
        let request = try reader.writeRequest(data, for: userId, over: base.revision, accessToken: session.accessToken)
        // A lock, an auto-lock or a sign-out since the procedure started: stop. Nothing
        // is awaited between this check and sending the write.
        guard !Task.isCancelled, await mayWrite() else { throw VaultProcedureError.discarded }

        let stored = try await send(request)
        if patch.allSatisfy({ Self.storedEqual(stored.account.metadata[$0.key], $0.value) }) { return }
        // Another device's row, and nothing was written over it.
        guard stored.revision != nil else { throw VaultProcedureError.notPersisted }
        throw purpose == .setup ? VaultProcedureError.alreadySetUp : VaultProcedureError.changedElsewhere
    }

    // MARK: Rules

    /// Rule 3 for the `vault` field. The write replaces a top-level key whole, so the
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

    private func freshRead() async throws -> VaultRead {
        let read = try await reader.read()
        guard read.account.userId == userId else { throw VaultProcedureError.accountChanged }
        return read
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

    /// Sends the write, once, and returns the row as it stands after it: the one it wrote, or
    /// what a new read shows when it wrote none.
    ///
    /// The server may have the write and only the answer was lost, so a failure here is not
    /// "nothing changed". A procedure that retries reads fresh first and recognises a write
    /// that landed.
    private func send(_ request: URLRequest) async throws -> VaultRead {
        let reply: ServerReply
        do {
            reply = try ServerReply(await urlSession.data(for: request))
        } catch {
            throw VaultProcedureError.notPersisted
        }
        let wasFirst = purpose == .setup && reply.errorCode.map(Self.hasAKey.contains) == true
        // The server's text is never passed on: the screen shows the web's copy.
        guard reply.isSuccess || wasFirst else { throw AuthGatewayError.server(message: "") }
        do {
            if !wasFirst, let written = try reply.vaultRow() { return written }
            return try await freshRead()
        } catch AuthGatewayError.sessionRejected {
            throw AuthGatewayError.sessionRejected
        } catch AuthGatewayError.keyNotInTable {
            throw AuthGatewayError.keyNotInTable
        } catch VaultProcedureError.accountChanged {
            throw VaultProcedureError.accountChanged
        } catch {
            throw VaultProcedureError.notPersisted
        }
    }
}
