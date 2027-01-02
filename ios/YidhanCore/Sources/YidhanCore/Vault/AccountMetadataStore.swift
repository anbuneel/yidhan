import Foundation

/// One read of the signed-in account: who it is and its key records, untyped. They are the
/// `data` of its row in `account_vaults`, under the names they had in `user_metadata`
/// before that.
public struct AccountMetadata: Sendable, Equatable {
    public let userId: LowercaseUUID
    /// As the server returned them. Empty for an account that is not set up, and only then.
    public let metadata: [String: JSONValue]

    public init(userId: LowercaseUUID, metadata: [String: JSONValue]) {
        self.userId = userId
        self.metadata = metadata
    }
}

/// What `user_metadata` holds for an account whose key records are in `account_vaults`. An
/// app from before the table reads it, and does not take the account for a new one. It
/// holds no key material, and is never key records.
public enum MovedMarker {
    public static let salt = "moved"
    public static let fields: [String: JSONValue] = [
        "encryption_salt": .string(salt),
        "vault": .object(["version": .integer(2)]),
    ]

    /// Whether `userMetadata` says that the account has a key: the marker does, and so does
    /// what an old app wrote. The table's insert trigger asks the same.
    public static func saysSetUp(_ userMetadata: [String: JSONValue]) -> Bool {
        fields.keys.contains { (userMetadata[$0] ?? .null) != .null }
    }
}

/// Reads the account's key records from the server. It has no way to write.
///
/// A procedure that takes only a reader cannot change the account. Milestone 166
/// (read-only) hands the vault procedures nothing but this.
public protocol AccountMetadataReader: Sendable {
    /// A fresh read, never a cached one. A procedure calls this immediately before every
    /// write and again after it. It throws when the server did not answer, and when the
    /// answer is neither the records nor "not set up": a failed read never looks like a new
    /// account.
    func readAccount() async throws -> AccountMetadata
}

/// Reads and writes the account's key records. The one adapter the vault goes through.
public protocol AccountMetadataStore: AccountMetadataReader {
    /// Replaces the records of the last `readAccount` with the same ones and `patch` over
    /// them, one top-level key at a time: a key in the patch replaces that key whole, and
    /// every other key stays. So a patch that carries `vault` must carry the whole vault
    /// object, unknown fields included.
    ///
    /// When another device wrote since that read, nothing is written, and it throws
    /// `changedElsewhere`, or `alreadySetUp` for a setup.
    func writeMetadata(_ patch: [String: JSONValue]) async throws
}

/// Why a vault procedure stopped. An error thrown by the store itself (no network, a
/// rejected write) passes through unchanged.
public enum VaultProcedureError: Error, Equatable, Sendable {
    /// The signed-in account is not the one the procedure started with.
    case accountChanged
    /// The account has no usable vault.
    case notReady
    /// The vault or the recovery wrap changed on another device since it was read.
    /// Nothing was written. Unlock again.
    case changedElsewhere
    /// A recovery key exists and the caller did not ask to replace it.
    case recoveryKeyExists
    /// The account was set up on another device first. Nothing was written.
    case alreadySetUp
    /// The stored vault or recovery wrap is `unsupported` or `malformed`. This build
    /// cannot read it, so it never writes over it.
    case unreadableStoredValue
    /// The keys in hand no longer open the vault key check.
    case keysDoNotVerify
    /// A wrap just built did not open again to the same key. Nothing was written.
    case selfCheckFailed
    /// The write was sent, but a read-back does not show it.
    case notPersisted
    /// The procedure was put away before it finished.
    case discarded
    /// A write was already sent, so the server may hold it. Retry it; do not replace it.
    case writeAlreadySent
    /// A setup without a recovery key was asked for, with a passphrase this app did not
    /// suggest. Those are easier to forget, so they need one.
    case notSuggested
    /// This setup goes without a recovery key, so it makes none.
    case setUpWithoutRecoveryKey
    /// This build is below `schema_version.min_ios_version`. Update before making this change.
    case clientOutdated
}

/// The server's current vault for an account, raw and typed.
struct FreshVault: Sendable {
    /// The whole account read.
    let account: AccountMetadata
    /// `vault` as stored. Writes merge into this.
    let raw: [String: JSONValue]
    let vault: VaultMetadata

    /// Reads fresh and requires the same user and a valid vault (`readFreshVault`).
    static func read(from reader: some AccountMetadataReader, userId: LowercaseUUID) async throws -> FreshVault {
        let account = try await reader.readAccount()
        guard account.userId == userId else { throw VaultProcedureError.accountChanged }
        guard
            let raw = account.metadata["vault"]?.objectValue,
            case .valid(let vault) = VaultMetadata.read(.object(raw))
        else {
            throw VaultProcedureError.notReady
        }
        return FreshVault(account: account, raw: raw, vault: vault)
    }
}
