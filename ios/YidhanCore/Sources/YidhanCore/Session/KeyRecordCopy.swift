import Foundation

/// Where the copy of the key records is kept on this phone, encrypted. There is one copy,
/// of one account. Each call has finished when it returns: a write of the account must not
/// go out before the old copy is gone.
protocol KeyRecordStorage: Sendable {
    /// Nil when there is none, and when it cannot be read. Neither says that the account
    /// has no vault.
    func load() -> Data?
    /// Puts `data` in place of the last copy. False when it is not stored; the last copy
    /// may then still be there.
    func save(_ data: Data) -> Bool
    /// True when none is left.
    func delete() -> Bool
}

/// The copy of the signed-in account's `KeyRecords`, kept up to date by every read of the
/// account that the server answers (`client-contract.md`, "The copy of the key records").
/// `AppSession` owns it.
@MainActor
public final class KeyRecordCopy {
    /// Set while a delete that failed is still owed. The copy is out of date then, so it is
    /// not used, and the delete is tried again at each use.
    nonisolated static let pendingDeleteKey = "yidhan-key-records-pending-delete"

    private let storage: any KeyRecordStorage
    private let defaults: UserDefaults
    /// The signed-in user. Set by the session.
    var user: () -> LowercaseUUID? = { nil }

    private var reads = 0
    /// The newest read that counts. An answer to an older one comes too late.
    private var newest = 0
    /// Writes of the account that have no answer yet.
    private var writesOut = 0
    /// What is stored, when this launch stored it: most reads bring the same records.
    private var stored: Data?

    init(storage: any KeyRecordStorage, defaults: UserDefaults) {
        self.storage = storage
        self.defaults = defaults
    }

    #if os(iOS)
    /// The real Keychain and `UserDefaults.standard`.
    public static func system() -> KeyRecordCopy {
        KeyRecordCopy(storage: SystemKeyRecordStorage(), defaults: .standard)
    }
    #endif

    /// Deletes the copy. The answer to a read that began before this is not kept.
    func forget() {
        ignoreReadsSoFar()
        delete()
    }

    /// For the first launch after an install: the Keychain outlives the app. True when
    /// none is left.
    func sweepAfterInstall() -> Bool {
        forget()
        return !defaults.bool(forKey: Self.pendingDeleteKey)
    }

    /// The copy, when it is `userId`'s and can be read.
    func load(for userId: LowercaseUUID) -> KeyRecords? {
        if defaults.bool(forKey: Self.pendingDeleteKey) { delete() }
        guard !defaults.bool(forKey: Self.pendingDeleteKey), let data = storage.load() else { return nil }
        return KeyRecords(data: data, userId: userId)
    }

    // MARK: Reads and writes of the account

    fileprivate func readBegins() -> Int {
        reads += 1
        return reads
    }

    private func ignoreReadsSoFar() {
        newest = readBegins()
    }

    fileprivate func writeBegins() {
        writesOut += 1
    }

    /// A read that began before this may hold what was there before the write.
    fileprivate func writeEnded() {
        writesOut -= 1
        ignoreReadsSoFar()
    }

    fileprivate func readEnded(_ number: Int, with account: AccountMetadata) {
        // Too late, or signed out meanwhile, or someone else is in.
        guard number >= newest, writesOut == 0, account.userId == user() else { return }
        newest = number
        guard let data = KeyRecords(of: account)?.data else { return delete() }
        guard data != stored else { return }
        if storage.save(data) {
            stored = data
            defaults.removeObject(forKey: Self.pendingDeleteKey)
        } else {
            // The last copy is out of date.
            delete()
        }
    }

    private func delete() {
        stored = nil
        if storage.delete() {
            defaults.removeObject(forKey: Self.pendingDeleteKey)
        } else {
            defaults.set(true, forKey: Self.pendingDeleteKey)
        }
    }

    /// `reader`, with every account it reads kept.
    func keeping(_ reader: any AccountMetadataReader) -> any AccountMetadataReader {
        KeptAccountReader(base: reader, copy: self)
    }

    /// The store `make` builds, with every account it reads kept. The copy goes right
    /// before a write is sent, since the write can land without the app hearing of it.
    /// Whether the write may go is asked after that.
    func keeping(
        mayWrite: @escaping @Sendable () async -> Bool,
        _ make: (@escaping @Sendable () async -> Bool) -> (any AccountMetadataStore)?
    ) -> (any AccountMetadataStore)? {
        make { [self] in
            await forget()
            return await mayWrite()
        }.map { KeptAccountStore(base: $0, copy: self) }
    }
}

private struct KeptAccountReader: AccountMetadataReader {
    let base: any AccountMetadataReader
    let copy: KeyRecordCopy

    func readAccount() async throws -> AccountMetadata {
        let number = await copy.readBegins()
        let account = try await base.readAccount()
        await copy.readEnded(number, with: account)
        return account
    }
}

private struct KeptAccountStore: AccountMetadataStore {
    let base: any AccountMetadataStore
    let copy: KeyRecordCopy

    func readAccount() async throws -> AccountMetadata {
        try await KeptAccountReader(base: base, copy: copy).readAccount()
    }

    func writeMetadata(_ patch: [String: JSONValue]) async throws {
        await copy.writeBegins()
        do {
            try await base.writeMetadata(patch)
        } catch {
            await copy.writeEnded()
            throw error
        }
        await copy.writeEnded()
    }
}

/// What an unlock reads: the account as the server has it. Only when the server gave no
/// answer for lack of a connection, the copy on this phone. An error or a refusal from the
/// server is an answer.
final class UnlockReader: AccountMetadataReader, @unchecked Sendable {
    private let base: ExpectedUserReader
    private let copy: KeyRecordCopy?
    private let lock = NSLock()
    private var used: KeyRecords?

    init(base: ExpectedUserReader, copy: KeyRecordCopy?) {
        self.base = base
        self.copy = copy
    }

    /// The copy, if that is what it gave.
    var usedCopy: KeyRecords? { lock.withLock { used } }

    func readAccount() async throws -> AccountMetadata {
        do {
            return try await base.readAccount()
        } catch AuthGatewayError.network {
            guard let records = await copy?.load(for: base.userId) else { throw AuthGatewayError.network }
            lock.withLock { used = records }
            return records.account
        }
    }
}
