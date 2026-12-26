import Foundation

/// What an unlock without a connection needs of an account, as the server last gave it
/// (`client-contract.md`, "The copy of the key records").
///
/// It holds the wrapped key, the salts and the key checks. It never holds the recovery
/// wrap, a passphrase or a key. It is for unlocking only, and never the base for a write.
struct KeyRecords: Equatable, Sendable {
    private static let format = 1
    private static let legacyFields = [
        "encryption_salt", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version",
    ]

    /// What the unlock reads. Any other field of the account is left out.
    let account: AccountMetadata

    private var vault: VaultMetadata? { Self.vault(in: account) }

    private static func vault(in account: AccountMetadata) -> VaultMetadata? {
        if case .valid(let vault) = VaultMetadata.read(account.metadata["vault"]) { vault } else { nil }
    }

    /// The one place that takes the records out of an account. Nil when `account` holds
    /// none: it is not set up, or its salt is the word `moved`, which says that the records
    /// are in a table this build does not read
    /// (`docs/plans/2026-12-21-vault-table-design.md`). The unlock refuses such a salt too.
    init?(of account: AccountMetadata) {
        guard let salt = account.metadata["encryption_salt"]?.stringValue, Base64.decode(salt)?.isEmpty == false else { return nil }
        var records: [String: JSONValue] = [:]
        for field in Self.legacyFields {
            switch account.metadata[field] {
            case .none, .array?, .object?: continue
            case let value?: records[field] = value
            }
        }
        // Without the recovery wrap. A vault this build cannot read opens nothing, here or
        // online.
        if let vault = Self.vault(in: account) { records["vault"] = .object(vault.jsonFields) }
        self.account = AccountMetadata(userId: account.userId, metadata: records)
    }

    /// The copy in `data`, or nil when it is not `userId`'s, or not one this build reads.
    init?(data: Data, userId: LowercaseUUID) {
        guard
            case .object(let stored)? = try? JSONDecoder().decode(JSONValue.self, from: data),
            stored["version"]?.positiveInteger == Self.format,
            stored["userId"]?.stringValue == userId.value,
            let records = stored["records"]?.objectValue
        else { return nil }
        self.init(of: AccountMetadata(userId: userId, metadata: records))
    }

    /// The same bytes for the same records.
    var data: Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(JSONValue.object([
            "version": .integer(Self.format),
            "userId": .string(account.userId.value),
            "records": .object(account.metadata),
        ]))
    }

    /// Whether `keys`, which these records opened, may stay open now that the server has
    /// given `fresh`: they are still the account's keys, and its passphrase has not
    /// changed since.
    ///
    /// A new passphrase wraps the same `K` again, so the key check alone does not show it.
    func stillHold(_ keys: MasterKey, fresh: AccountMetadata) -> Bool {
        guard
            fresh.userId == account.userId,
            StoredKeyCheck.select(from: fresh.metadata).verifies(keys, userId: fresh.userId)
        else { return false }
        switch (vault, Self.vault(in: fresh)) {
        case (nil, nil):
            // Never moved to a vault. No client changes the passphrase of such an account.
            return true
        case (nil, let now?):
            // Another device has moved it, with the passphrase it had. Every change after
            // that counts up.
            return now.wrapVersion == 1 && now.keyCheckVersion == 1
        case (_?, nil):
            return false
        case (let then?, let now?):
            return sameStoredString(now.wrappedKey, then.wrappedKey) && now.keyCheckVersion == then.keyCheckVersion
        }
    }
}
