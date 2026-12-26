import Foundation
import Testing
@testable import YidhanCore

// Shared by the Face ID tests. The Keychain here is a dictionary in memory: no test
// reaches the Mac's own Keychain. Every id and key is fake.

/// A Keychain in memory, with knobs for each prompt outcome.
final class FakeBiometricKeychain: BiometricKeychain, @unchecked Sendable {
    struct Item {
        var key: Data
        var info: BiometricItemInfo
    }

    struct StoreCall {
        let userId: String
        let key: Data
        let info: BiometricItemInfo
    }

    private let lock = NSLock()
    private var items: [String: Item] = [:]
    private var calls: [StoreCall] = []
    private var keysReturned: [MasterKey] = []
    private var reads = 0
    private var confirms = 0
    private var deletes: [String] = []
    private var deleteAlls = 0
    private var availabilityCalls = 0

    /// Setting `.notEnrolled` drops every item, as iOS does for a `.biometryCurrentSet`
    /// item when the last face or finger is removed.
    var availabilityValue: BiometricAvailability = .available(.faceID) {
        didSet {
            if case .notEnrolled = availabilityValue { lock.withLock { items = [:] } }
        }
    }
    /// Deletes fail while set, and leave the items in place.
    var deleteFails = false
    var state: Data? = Data([1, 2, 3])
    /// How the next prompts end. `.success` lets the read go ahead.
    var promptResult: BiometricPromptResult = .success
    var confirmResult: BiometricPromptResult = .success
    /// After the prompt passes, the item no longer opens.
    var invalidated = false
    /// After the prompt passes, the read fails with this status (the device locked).
    var readFailure: Int32?
    /// Every store fails with this status.
    var storeFailure: Int32?
    /// When set, `readKey` waits here after the prompt, before it reads.
    var gateInRead: Gate?
    /// When set, `confirmUser` waits here before it answers.
    var gateInConfirm: Gate?

    func availability() -> BiometricAvailability {
        lock.withLock { availabilityCalls += 1 }
        return lock.withLock { availabilityValue }
    }
    func biometricState() -> Data? { lock.withLock { state } }

    func confirmUser(reason: String) async -> BiometricPromptResult {
        lock.withLock { confirms += 1 }
        if let gateInConfirm { await gateInConfirm.pass() }
        return lock.withLock { confirmResult }
    }

    /// Presence only, as a real iPhone answers before the prompt. The attributes come
    /// back with the key, from `readKey`.
    func hasItem(for userId: LowercaseUUID) -> Bool {
        lock.withLock { items[userId.value] != nil }
    }

    func store(_ keys: MasterKey, info: BiometricItemInfo, for userId: LowercaseUUID) throws {
        let key = keys.bytes
        try lock.withLock {
            calls.append(StoreCall(userId: userId.value, key: key, info: info))
            if let storeFailure { throw BiometricKeychainError.status(storeFailure) }
            items[userId.value] = Item(key: key, info: info)
        }
    }

    func readKey(for userId: LowercaseUUID, reason: String) async -> BiometricKeyRead {
        lock.withLock { reads += 1 }
        let prompt = lock.withLock { promptResult }
        guard prompt == .success else { return .prompt(prompt) }
        // The key is read before the gate, so a lock or sign-out that lands at the gate
        // meets a key already in hand, as with a real read that is under way.
        let read: BiometricKeyRead = lock.withLock {
            if let readFailure { return .failure(readFailure) }
            guard !invalidated, let item = items[userId.value] else { return .invalidated }
            guard let keys = try? MasterKey(bytes: item.key) else { return .failure(-1) }
            keysReturned.append(keys)
            return .key(keys, item.info)
        }
        if let gateInRead { await gateInRead.pass() }
        return read
    }

    func delete(for userId: LowercaseUUID) -> Bool {
        lock.withLock {
            deletes.append(userId.value)
            if deleteFails { return false }
            items[userId.value] = nil
            return true
        }
    }

    func deleteAll() -> Bool {
        lock.withLock {
            deleteAlls += 1
            if deleteFails { return false }
            items = [:]
            return true
        }
    }

    // MARK: For tests

    /// Puts an item in directly, as an earlier install or another user would have left it.
    func plant(key: Data, info: BiometricItemInfo, for userId: String) {
        lock.withLock { items[userId] = Item(key: key, info: info) }
    }

    func item(for userId: LowercaseUUID) -> Item? { lock.withLock { items[userId.value] } }
    var itemCount: Int { lock.withLock { items.count } }
    var storeCalls: [StoreCall] { lock.withLock { calls } }
    var returnedKeys: [MasterKey] { lock.withLock { keysReturned } }
    var readCount: Int { lock.withLock { reads } }
    var confirmCount: Int { lock.withLock { confirms } }
    /// How often the device was asked what Face ID can do.
    var availabilityCount: Int { lock.withLock { availabilityCalls } }
    var deleteAllCount: Int { lock.withLock { deleteAlls } }
}

/// A fresh, empty `UserDefaults` suite, removed when the test ends.
final class BiometricTestDefaults {
    let name = "yidhan-test-biometric-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: name)!
    }

    deinit {
        defaults.removePersistentDomain(forName: name)
    }
}

/// A session harness with Face ID attached over a fake Keychain.
@MainActor
struct BiometricHarness {
    let base: SessionHarness
    let keychain: FakeBiometricKeychain
    let testDefaults: BiometricTestDefaults
    let biometric: BiometricUnlock

    var session: AppSession { base.session }
    var gateway: FakeAuthGateway { base.gateway }

    /// - Parameters:
    ///   - installed: false to see the first launch after an install.
    ///   - keyRecords: where the copy of the key records goes. Nil: the session keeps none.
    init(accounts: [String], installed: Bool = true, keyRecords: FakeKeyRecordStorage? = nil) {
        keychain = FakeBiometricKeychain()
        testDefaults = BiometricTestDefaults()
        base = SessionHarness(accounts: accounts, keyRecords: keyRecords)
        if installed { testDefaults.defaults.set(true, forKey: BiometricUnlock.installMarkerKey) }
        biometric = BiometricUnlock(keychain: keychain, defaults: testDefaults.defaults)
        base.session.attachBiometric(biometric)
    }

    /// The same phone after the app's process has ended.
    init(relaunching last: BiometricHarness, as name: String) {
        keychain = last.keychain
        testDefaults = last.testDefaults
        base = SessionHarness(relaunching: last.base, as: name)
        biometric = BiometricUnlock(keychain: keychain, defaults: testDefaults.defaults)
        base.session.attachBiometric(biometric)
    }

    func store(_ name: String) -> FakeAccountStore {
        guard let store = base.stores[name] else { fatalError("no store \(name)") }
        return store
    }

    func userId(_ name: String) -> LowercaseUUID {
        store(name).userId
    }

    /// Signs in, unlocks with the passphrase and turns Face ID on.
    func enrol(_ name: String) async {
        await base.signInAndUnlock(name)
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        await session.setBiometricUnlock(true)
    }

    /// Enrols, then auto-locks, which keeps the item.
    func enrolAndAutoLock(_ name: String) async {
        await enrol(name)
        session.lock(reason: .autoLock)
    }
}

/// Sets one field inside `vault`, as another device's write would.
func setVaultField(_ store: FakeAccountStore, _ field: String, _ value: JSONValue) {
    var metadata = store.metadata
    guard case .object(var vault)? = metadata["vault"] else { fatalError("no vault object") }
    vault[field] = value
    metadata["vault"] = .object(vault)
    store.metadata = metadata
}

func vaultKeyCheckVersion(_ store: FakeAccountStore) -> Int? {
    guard case .valid(let vault) = VaultMetadata.read(store.metadata["vault"]) else { return nil }
    return vault.keyCheckVersion
}

func randomKeyBytes() -> Data {
    Data((0..<MasterKey.byteCount).map { _ in UInt8.random(in: 0...255) })
}
