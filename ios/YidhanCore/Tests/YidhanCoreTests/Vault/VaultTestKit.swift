import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

// Shared by the vault tests. Every passphrase, key, recovery key and id here is fake.

// MARK: The fake metadata store

struct FakeStoreError: Error, Equatable {
    let reason: String
}

/// An in-memory account that records every read and every write. `writeMetadata`
/// merges one top-level key at a time, as the auth server does: a key in the patch
/// replaces that key whole, and a null value removes it.
final class FakeAccountStore: AccountMetadataStore, @unchecked Sendable {
    enum WriteBehaviour {
        /// The write lands.
        case apply
        /// The write is refused and nothing changes.
        case fail
        /// The write lands, and the caller is told it failed: a lost response.
        case applyThenFail
    }

    private let lock = NSLock()
    private var storedUserId: LowercaseUUID
    private var storedMetadata: [String: JSONValue] {
        didSet { revision += 1 }
    }
    /// Moves with every write, by anyone.
    private var revision = 1
    /// The revision of the last read, and whether the account was set up then. As in the real
    /// store, a write that lost to another one since changes nothing.
    private var decidedFrom: (revision: Int, wasSetUp: Bool)?
    private var recordedWrites: [[String: JSONValue]] = []
    private var readNumber = 0
    private var nextWrites: [WriteBehaviour] = []
    private var readHook: (@Sendable (Int, inout [String: JSONValue], inout LowercaseUUID) throws -> Void)?

    init(userId: LowercaseUUID, metadata: [String: JSONValue]) {
        storedUserId = userId
        storedMetadata = metadata
    }

    /// Every patch passed to `writeMetadata`, in order, whether it landed or not.
    var writes: [[String: JSONValue]] { lock.withLock { recordedWrites } }
    var readCount: Int { lock.withLock { readNumber } }
    var metadata: [String: JSONValue] {
        get { lock.withLock { storedMetadata } }
        set { lock.withLock { storedMetadata = newValue } }
    }
    var userId: LowercaseUUID {
        get { lock.withLock { storedUserId } }
        set { lock.withLock { storedUserId = newValue } }
    }

    /// How the next writes behave, in order. Writes after these land.
    func script(writes behaviours: WriteBehaviour...) {
        lock.withLock { nextWrites = behaviours }
    }

    /// Runs before each read is answered, with the read's number from 1. It can change
    /// the account, as another device would, or throw, as a dead network would.
    func beforeRead(_ hook: @escaping @Sendable (Int, inout [String: JSONValue], inout LowercaseUUID) throws -> Void) {
        lock.withLock { readHook = hook }
    }

    func readAccount() async throws -> AccountMetadata {
        try lock.withLock {
            readNumber += 1
            var metadata = storedMetadata
            try readHook?(readNumber, &metadata, &storedUserId)
            if metadata != storedMetadata { storedMetadata = metadata }
            decidedFrom = (revision, !metadata.isEmpty)
            return AccountMetadata(userId: storedUserId, metadata: storedMetadata)
        }
    }

    func writeMetadata(_ patch: [String: JSONValue]) async throws {
        try lock.withLock {
            recordedWrites.append(patch)
            let behaviour = nextWrites.isEmpty ? WriteBehaviour.apply : nextWrites.removeFirst()
            if behaviour == .fail { throw FakeStoreError(reason: "write refused") }
            if let decidedFrom, decidedFrom.revision != revision {
                throw decidedFrom.wasSetUp ? VaultProcedureError.changedElsewhere : VaultProcedureError.alreadySetUp
            }
            for (key, value) in patch {
                if value == .null {
                    storedMetadata.removeValue(forKey: key)
                } else {
                    storedMetadata[key] = value
                }
            }
            // The writer knows the row it wrote.
            decidedFrom?.revision = revision
            if behaviour == .applyThenFail { throw FakeStoreError(reason: "response lost") }
        }
    }
}

/// A store that can only read. What milestone 166 hands the unlock.
struct ReadOnlyView: AccountMetadataReader {
    let store: FakeAccountStore
    func readAccount() async throws -> AccountMetadata { try await store.readAccount() }
}

// MARK: Fixed randomness

/// Hands out fixed chunks in order, as the vector script's `withFixedRandom` does.
/// Records an issue when the code asks for a different length or for more than was
/// queued.
final class FixedRandomQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [Data]

    init(_ chunks: [Data]) { self.chunks = chunks }
    convenience init(hex: [String]) { self.init(hex.map(unhex)) }

    var remaining: Int { lock.withLock { chunks.count } }

    var random: VaultRandom {
        VaultRandom { [self] count in
            lock.withLock {
                guard !chunks.isEmpty else {
                    Issue.record("the code asked for more random bytes than the vector fixes")
                    return Data(repeating: 0xEE, count: count)
                }
                let next = chunks.removeFirst()
                if next.count != count {
                    Issue.record("the code asked for \(count) random bytes; the vector has \(next.count) next")
                    return Data(repeating: 0xEE, count: count)
                }
                return next
            }
        }
    }
}

extension VaultRandom {
    /// Fixed bytes by label and draw number, for vaults the Swift tests build themselves.
    static func labelled(_ label: String) -> VaultRandom {
        let counter = Counter()
        return VaultRandom { count in
            SwiftVectors.fakeBytes("\(label):\(counter.next())", count)
        }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}

func isoDate(_ text: String) -> Date {
    guard let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) else {
        fatalError("not an ISO date: \(text)")
    }
    return date
}

// MARK: The new parts of web-vectors.json

struct RecoveryKeyTextVectors: Decodable {
    struct Format: Decodable {
        let name: String
        let bytesHex: String
        let text: String
    }
    struct Parse: Decodable {
        let name: String
        let input: String
        let bytesHex: String?
    }
    let byteCount: Int
    let canonical: String
    let format: [Format]
    let parse: [Parse]
}

struct PassphrasePolicyVectors: Decodable {
    struct Strength: Decodable {
        let label: String
        let score: Int
    }
    struct Case: Decodable {
        let name: String
        let passphrase: String
        let utf16Length: Int
        let strength: Strength?
        let error: String?
    }
    let minimumLength: Int
    let cases: [Case]
}

struct VaultVectors: Decodable {
    struct Attempt: Decodable {
        let passphrase: String
        let passphraseUtf8Hex: String
        /// `unlocked`, `wrong`, `error` or `not-set-up`.
        let result: String
        let masterKeyHex: String?
        let hasMigration: Bool?
        let offerRecoveryKey: Bool?
        let error: String?
        /// What the web's unlock wrote. Only the key-check upgrade writes.
        let writes: [[String: JSONValue]]
    }
    struct Account: Decodable {
        let name: String
        let userId: String
        let metadata: [String: JSONValue]
        let attempts: [Attempt]
    }
    struct Procedure: Decodable {
        let name: String
        let userId: String
        let passphrase: String?
        let masterKeyHex: String
        let now: String?
        let randomHex: [String]
        let recoveryKeyText: String?
        let replacedRecoveryKeyText: String?
        let replace: Bool?
        let oldPassphrase: String?
        let newPassphrase: String?
        let before: [String: JSONValue]
        let writes: [[String: JSONValue]]
        let after: [String: JSONValue]
    }
    struct VaultClass: Decodable {
        let name: String
        let present: Bool
        let raw: JSONValue?
        let status: String
        let recoveryWrapStatus: String?
        let hasRecoveryWrap: Bool?
        let wrapVersion: Int?
        let keyCheckVersion: Int?

        /// The stored value: nil when the field is absent, `.null` when it is null.
        var stored: JSONValue? { present ? (raw ?? .null) : nil }
    }
    struct RecoveryClass: Decodable {
        let name: String
        let present: Bool
        let raw: JSONValue?
        let status: String
        let recoveryVersion: Int?

        var stored: JSONValue? { present ? (raw ?? .null) : nil }
    }
    struct Classes: Decodable {
        let vault: [VaultClass]
        let recoveryWrap: [RecoveryClass]
    }
    let accounts: [Account]
    let procedures: [Procedure]
    let metadataClasses: Classes

    func account(_ name: String) -> Account {
        guard let account = accounts.first(where: { $0.name == name }) else { fatalError("no account vector named \(name)") }
        return account
    }

    func procedure(_ name: String) -> Procedure {
        guard let procedure = procedures.first(where: { $0.name == name }) else { fatalError("no procedure vector named \(name)") }
        return procedure
    }
}

extension VaultVectors.Account {
    var account: AccountMetadata { AccountMetadata(userId: uuid(userId), metadata: metadata) }
    var store: FakeAccountStore { FakeAccountStore(userId: uuid(userId), metadata: metadata) }

    /// The passphrase of the first attempt the web unlocked with.
    var rightPassphrase: String {
        guard let attempt = attempts.first(where: { $0.result == "unlocked" }) else { fatalError("\(name) never unlocks") }
        return attempt.passphrase
    }

    var masterKey: MasterKey {
        guard
            let hex = attempts.first(where: { $0.result == "unlocked" })?.masterKeyHex,
            let key = try? MasterKey(bytes: unhex(hex))
        else {
            fatalError("\(name) has no master key")
        }
        return key
    }
}

extension VaultVectors.Procedure {
    /// The recovery key text of a procedure that has one.
    var recoveryKey: String {
        guard let recoveryKeyText else { fatalError("\(name) has no recovery key") }
        return recoveryKeyText
    }

    var masterKey: MasterKey {
        guard let key = try? MasterKey(bytes: unhex(masterKeyHex)) else { fatalError("bad master key vector") }
        return key
    }
}

// MARK: Reading results

extension VaultMetadata.Read {
    /// The status name the web uses.
    var statusName: String {
        switch self {
        case .absent: "absent"
        case .valid: "valid"
        case .unsupported: "unsupported"
        case .malformed: "malformed"
        }
    }

    var vault: VaultMetadata? {
        if case .valid(let vault) = self { return vault }
        return nil
    }
}

extension RecoveryWrapMetadata.Read {
    var statusName: String {
        switch self {
        case .absent: "absent"
        case .valid: "valid"
        case .unsupported: "unsupported"
        case .malformed: "malformed"
        }
    }
}

extension PassphraseUnlock.Outcome {
    var unlocked: PassphraseUnlock.Unlocked? {
        if case .unlocked(let unlocked) = self { return unlocked }
        return nil
    }

    var isWrongPassphrase: Bool {
        if case .wrongPassphrase = self { return true }
        return false
    }
}

extension RecoveryUnlock.Outcome {
    var pending: PendingRecovery? {
        if case .opened(let pending) = self { return pending }
        return nil
    }

    var name: String {
        switch self {
        case .opened: "opened"
        case .invalidKey: "invalidKey"
        case .wrongKey: "wrongKey"
        case .unavailable: "unavailable"
        }
    }
}

/// The stored vault object of an account, or an empty object.
func vaultObject(_ metadata: [String: JSONValue]) -> [String: JSONValue] {
    metadata["vault"]?.objectValue ?? [:]
}

/// The same metadata with one field of the vault changed. Nil removes the field.
func settingVaultField(_ metadata: [String: JSONValue], _ key: String, to value: JSONValue?) -> [String: JSONValue] {
    var copy = metadata
    var vault = vaultObject(metadata)
    vault[key] = value
    copy["vault"] = .object(vault)
    return copy
}

/// A note encrypted under `keys`, to show whether keys can read notes.
func sealedProbeNote(keys: MasterKey, userId: LowercaseUUID) throws -> (fields: StoredNoteFields, noteId: LowercaseUUID) {
    let noteId = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0009")
    let note = try ValidatedNote(title: "A fake note", content: "<p>Only the account's keys read this.</p>")
    let sealed = try NoteCipher.encrypt(note, noteId: noteId, userId: userId, keys: keys)
    let fields = StoredNoteFields(
        title: "",
        content: "",
        encryptedPayload: sealed.ciphertext,
        encryptionIv: sealed.iv,
        encryptionVersion: sealed.version,
        contentHash: sealed.contentHash
    )
    return (fields, noteId)
}

/// The legacy salt an account stores, as bytes.
func storedSalt(_ metadata: [String: JSONValue]) throws -> Data {
    guard let text = metadata["encryption_salt"]?.stringValue, let salt = Base64.decode(text) else {
        throw FakeStoreError(reason: "the account has no readable encryption_salt")
    }
    return salt
}
