import Foundation
import Testing
@testable import YidhanCore

// Shared by the session tests. Every email, password, passphrase and id here is fake.

/// Holds callers at a point until the test opens it, and tells the test when the first
/// caller has arrived.
actor Gate {
    private var isOpen = false
    private var arrivals = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        arrivals += 1
        watchers.forEach { $0.resume() }
        watchers = []
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func untilArrived() async {
        guard arrivals == 0 else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// A clock the test moves by hand.
@MainActor
final class TestClock {
    var current = ContinuousClock.now

    func advance(by duration: Duration) {
        current = current.advanced(by: duration)
    }

    var now: @MainActor () -> ContinuousClock.Instant { { [unowned self] in self.current } }
}

/// An auth backend in memory. Accounts are `FakeAccountStore`s from the vault tests, so
/// any write would show in `store.writes`; the gateway itself has no write method.
final class FakeAuthGateway: AuthGateway, @unchecked Sendable {
    struct Account {
        let password: String
        let store: FakeAccountStore
    }

    enum ReadBehaviour {
        case answer
        case rejectSession
        case network
        case serverError
        case keyNotInTable
        case cancelled
    }

    private let lock = NSLock()
    private var accounts: [String: Account] = [:]
    private var signedIn: FakeAccountStore?
    private var restoreAnswer: Result<SignedInUser?, AuthGatewayError> = .success(nil)
    private var readBehaviour = ReadBehaviour.answer
    private var signInError: AuthGatewayError?
    private(set) var signInCount = 0
    private(set) var signOutCount = 0
    private(set) var readCount = 0
    private(set) var restoreCount = 0
    /// Gates for single reads, by read number from 1. Each waits before it answers.
    var gateForRead: [Int: Gate] = [:]
    /// How single reads behave, by read number from 1. Others use `reads(_:)`.
    var behaviourForRead: [Int: ReadBehaviour] = [:]
    /// Gates for single restores, by call number from 1.
    var gateForRestore: [Int: Gate] = [:]
    /// When set, the server sign-out waits here before it finishes.
    var gateInSignOut: Gate?
    /// When set, every account read waits here before it answers.
    var gateBeforeRead: Gate?
    /// When set, every account read takes the account, then waits here before it
    /// returns it. The account in hand is the one signed in when the read began.
    var gateAfterRead: Gate?
    /// The library pull (166-2). Set before the session is built.
    var puller: (any NotePuller)?
    /// OAuth sign-in (169-2): the account each provider signs in, by email. A provider
    /// with none throws `oauthError`, or `.providerError` when that is nil too.
    var oauthAccounts: [OAuthProvider: String] = [:]
    var oauthError: (any Error)?
    /// When set, an OAuth sign-in waits here, as if the sheet were up.
    var gateInOAuth: Gate?
    /// When set, a password sign-in waits here before it answers.
    var gateInSignIn: Gate?
    private(set) var oauthCount = 0
    private(set) var oauthCancelCount = 0

    /// The gate the real gateway sends every request through.
    let gate = RequestGate()
    var requestGate: RequestGate? { gate }
    /// What reached the server, in order: "read", "write", and the names given to `request`.
    private var recordedCalls: [String] = []
    /// Off: no store for writes, as a gateway that cannot write.
    var writes = false
    /// Runs right before a write is sent, after `mayWrite` said yes.
    var beforeWrite: @Sendable () throws -> Void = {}
    /// Answer returned by `readMinIosVersion()`. Defaults to `.minVersion(1)` (fail-open / up to date).
    private var minIosVersionAnswer: ClientVersionRead = .minVersion(1)
    private(set) var minIosVersionReadCount = 0

    func setMinIosVersion(_ read: ClientVersionRead) {
        lock.withLock { minIosVersionAnswer = read }
    }

    func readMinIosVersion() async -> ClientVersionRead {
        lock.withLock {
            minIosVersionReadCount += 1
            return minIosVersionAnswer
        }
    }

    var calls: [String] {
        get { lock.withLock { recordedCalls } }
        set { lock.withLock { recordedCalls = newValue } }
    }

    private var recordedMarks: [LowercaseUUID] = []
    /// The accounts whose `user_metadata` was asked to hold the marker, in order.
    var marked: [LowercaseUUID] { lock.withLock { recordedMarks } }

    func markMetadataMoved(for userId: LowercaseUUID) async {
        guard (try? await gate.pass()) != nil else { return }
        lock.withLock { recordedMarks.append(userId) }
    }

    /// Any other request, as a pull or a send makes it.
    func request(_ name: String = "request") async throws {
        try await gate.pass()
        lock.withLock { recordedCalls.append(name) }
    }

    var notePuller: (any NotePuller)? { puller.map { GatedPuller(base: $0, gate: gate) } }

    private struct GatedPuller: NotePuller {
        let base: any NotePuller
        let gate: RequestGate

        func pull(for userId: LowercaseUUID) async throws -> PulledRows {
            do { try await gate.pass() } catch is URLError { throw AuthGatewayError.network }
            return try await base.pull(for: userId)
        }
    }

    func accountSetupStore(for userId: LowercaseUUID, mayWrite: @escaping @Sendable () async -> Bool) -> (any AccountMetadataStore)? {
        writes ? Store(gateway: self, mayWrite: mayWrite) : nil
    }

    func metadataStore(for userId: LowercaseUUID, mayWrite: @escaping @Sendable () async -> Bool) -> (any AccountMetadataStore)? {
        writes ? Store(gateway: self, mayWrite: mayWrite) : nil
    }

    private struct Store: AccountMetadataStore {
        let gateway: FakeAuthGateway
        let mayWrite: @Sendable () async -> Bool

        func readAccount() async throws -> AccountMetadata { try await gateway.read() }

        func writeMetadata(_ patch: [String: JSONValue]) async throws {
            guard await mayWrite() else { throw VaultProcedureError.discarded }
            guard let store = gateway.lock.withLock({ gateway.recordedCalls.append("write"); return gateway.signedIn }) else {
                throw AuthGatewayError.sessionRejected
            }
            try gateway.beforeWrite()
            try await store.writeMetadata(patch)
        }
    }

    func add(email: String, password: String, store: FakeAccountStore) {
        lock.withLock { accounts[email] = Account(password: password, store: store) }
    }

    func restore(_ answer: Result<SignedInUser?, AuthGatewayError>) {
        lock.withLock { restoreAnswer = answer }
    }

    func reads(_ behaviour: ReadBehaviour) {
        lock.withLock { readBehaviour = behaviour }
    }

    func failSignIn(_ error: AuthGatewayError?) {
        lock.withLock { signInError = error }
    }

    /// Signs a stored account in without going through `signIn`, as a stored session.
    func setSignedIn(_ store: FakeAccountStore?) {
        lock.withLock { signedIn = store }
    }

    var allWrites: [[String: JSONValue]] {
        lock.withLock { accounts.values.flatMap { $0.store.writes } }
    }

    func restoreSession() async throws -> SignedInUser? {
        let number = lock.withLock { restoreCount += 1; return restoreCount }
        if let gate = gateForRestore[number] { await gate.pass() }
        return try lock.withLock { try restoreAnswer.get() }
    }

    func signIn(email: String, password: String) async throws -> SignedInUser {
        if let gateInSignIn { await gateInSignIn.pass() }
        return try lock.withLock {
            signInCount += 1
            if let signInError { throw signInError }
            guard let account = accounts[email], account.password == password else {
                throw AuthGatewayError.server(message: "Invalid login credentials")
            }
            signedIn = account.store
            return SignedInUser(id: account.store.userId)
        }
    }

    func signIn(with provider: OAuthProvider) async throws -> SignedInUser {
        lock.withLock { oauthCount += 1 }
        if let gateInOAuth { await gateInOAuth.pass() }
        return try lock.withLock {
            if let oauthError { throw oauthError }
            guard let email = oauthAccounts[provider], let account = accounts[email] else {
                throw OAuthSignInError.providerError
            }
            signedIn = account.store
            return SignedInUser(id: account.store.userId)
        }
    }

    @MainActor func cancelOAuthSignIn() {
        lock.withLock { oauthCancelCount += 1 }
    }

    func signOut() async {
        lock.withLock {
            signOutCount += 1
            signedIn = nil
        }
        if let gateInSignOut { await gateInSignOut.pass() }
    }

    var metadataReader: any AccountMetadataReader { Reader(gateway: self) }

    private struct Reader: AccountMetadataReader {
        let gateway: FakeAuthGateway
        func readAccount() async throws -> AccountMetadata { try await gateway.read() }
    }

    private func read() async throws -> AccountMetadata {
        if let gateBeforeRead { await gateBeforeRead.pass() }
        let number = lock.withLock { readCount += 1; recordedCalls.append("read"); return readCount }
        if let gate = gateForRead[number] { await gate.pass() }
        let (store, behaviour): (FakeAccountStore?, ReadBehaviour) = lock.withLock {
            (signedIn, behaviourForRead[number] ?? readBehaviour)
        }
        switch behaviour {
        case .answer: break
        case .rejectSession:
            lock.withLock { signedIn = nil }
            throw AuthGatewayError.sessionRejected
        case .network: throw AuthGatewayError.network
        case .serverError: throw AuthGatewayError.server(message: "")
        case .keyNotInTable: throw AuthGatewayError.keyNotInTable
        case .cancelled: throw CancellationError()
        }
        guard let store else { throw AuthGatewayError.sessionRejected }
        let account = try await store.readAccount()
        // A key with no salt is in no row of the table: the real reader finds it in
        // `user_metadata`.
        if account.metadata["encryption_salt"] == nil, MovedMarker.saysSetUp(account.metadata) { throw AuthGatewayError.keyNotInTable }
        if let gateAfterRead { await gateAfterRead.pass() }
        return account
    }
}

extension VaultVectors {
    /// A harness account by this name is the one the web's recovery reset started from: a
    /// vault with a recovery wrap, whose recovery key and next passphrase are known.
    static let recoveryAccountName = "recovery-reset"
}

extension VaultVectors.Account {
    static var recovery: VaultVectors.Account {
        let reset = Fixtures.web.vault.procedure("recovery-reset")
        let attempt = VaultVectors.Attempt(
            passphrase: reset.oldPassphrase!, passphraseUtf8Hex: "", result: "unlocked", masterKeyHex: reset.masterKeyHex,
            hasMigration: false, offerRecoveryKey: false, error: nil, writes: []
        )
        return VaultVectors.Account(name: VaultVectors.recoveryAccountName, userId: reset.userId, metadata: reset.before, attempts: [attempt])
    }

    /// A fake email for this vector account.
    var email: String { "\(name)@example.invalid" }
    static let password = "fake-password-1"

    var wrongPassphrase: String {
        guard let attempt = attempts.first(where: { $0.result == "wrong" }) else { return "not the passphrase at all" }
        return attempt.passphrase
    }
}

/// A session over a fake gateway that holds the named vector accounts.
@MainActor
struct SessionHarness {
    let gateway: FakeAuthGateway
    let clock = TestClock()
    /// Where the copy of the key records goes. Nil: the session keeps none.
    let keyRecords: FakeKeyRecordStorage?
    let keyRecordDefaults: BiometricTestDefaults?
    /// Every unlock result the real procedure returned, kept so a test can check that a
    /// key the session dropped was wiped.
    let unlocks = UnlockRecorder()
    /// Answers the session's library pulls. Empty until a test gives it rows.
    let puller = FakeNotePuller()
    let session: AppSession
    let accounts: [String: VaultVectors.Account]
    let stores: [String: FakeAccountStore]

    init(accounts names: [String], keyRecords: FakeKeyRecordStorage? = nil) {
        self.keyRecords = keyRecords
        gateway = FakeAuthGateway()
        keyRecordDefaults = keyRecords == nil ? nil : BiometricTestDefaults()
        var accounts: [String: VaultVectors.Account] = [:]
        var stores: [String: FakeAccountStore] = [:]
        for name in names {
            let account = name == VaultVectors.recoveryAccountName ? .recovery : Fixtures.web.vault.account(name)
            let store = account.store
            accounts[name] = account
            stores[name] = store
            gateway.add(email: account.email, password: VaultVectors.Account.password, store: store)
        }
        self.accounts = accounts
        self.stores = stores
        gateway.puller = puller
        session = Self.makeSession(gateway, clock, unlocks, keyRecords, keyRecordDefaults)
    }

    /// The same phone after the app's process has ended: a new session over what the phone
    /// and the server hold. The caller starts it.
    init(relaunching last: SessionHarness, as name: String) {
        gateway = last.gateway
        accounts = last.accounts
        stores = last.stores
        keyRecords = last.keyRecords
        keyRecordDefaults = last.keyRecordDefaults
        gateway.puller = puller
        gateway.setSignedIn(last.stores[name])
        gateway.restore(.success(last.stores[name].map { SignedInUser(id: $0.userId) }))
        session = Self.makeSession(gateway, clock, unlocks, keyRecords, keyRecordDefaults)
    }

    private static func makeSession(
        _ gateway: FakeAuthGateway, _ clock: TestClock, _ unlocks: UnlockRecorder,
        _ keyRecords: FakeKeyRecordStorage?, _ defaults: BiometricTestDefaults?
    ) -> AppSession {
        let copy = keyRecords.map { KeyRecordCopy(storage: $0, defaults: defaults!.defaults) }
        return AppSession(gateway: gateway, keyRecords: copy, now: clock.now) { passphrase, reader in
            let outcome = try await PassphraseUnlock.unlock(passphrase: passphrase, reader: reader)
            if case .unlocked(let unlocked) = outcome { unlocks.record(unlocked) }
            return outcome
        }
    }

    func account(_ name: String) -> VaultVectors.Account {
        guard let account = accounts[name] else { fatalError("harness has no \(name)") }
        return account
    }

    /// Launch with nothing stored, then sign in.
    func signIn(_ name: String) async {
        if session.screen == .starting { await session.start() }
        await session.signIn(email: account(name).email, password: VaultVectors.Account.password)
    }

    func signInAndUnlock(_ name: String) async {
        await signIn(name)
        await session.unlock(passphrase: account(name).rightPassphrase)
    }
}

func hex(_ key: MasterKey) -> String {
    key.bytes.map { String(format: "%02x", $0) }.joined()
}

/// Records what `PassphraseUnlock.unlock` returned, across the detached task.
final class UnlockRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [PassphraseUnlock.Unlocked] = []

    func record(_ unlocked: PassphraseUnlock.Unlocked) {
        lock.withLock { recorded.append(unlocked) }
    }

    var all: [PassphraseUnlock.Unlocked] {
        lock.withLock { recorded }
    }
}

/// The copy of the key records in memory, with knobs for a Keychain that fails.
final class FakeKeyRecordStorage: KeyRecordStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    private var log: [String] = []
    var loadFails = false
    var saveFails = false
    var deleteFails = false
    /// Runs before each call, with its name.
    var before: @Sendable (String) -> Void = { _ in }

    var stored: Data? {
        get { lock.withLock { data } }
        set { lock.withLock { data = newValue } }
    }
    var text: String? { stored.map { String(decoding: $0, as: UTF8.self) } }
    var used: [String] {
        get { lock.withLock { log } }
        set { lock.withLock { log = newValue } }
    }

    private func use(_ name: String) {
        lock.withLock { log.append(name) }
        before(name)
    }

    func load() -> Data? {
        use("load")
        return loadFails ? nil : stored
    }

    func save(_ data: Data) -> Bool {
        use("save")
        if saveFails { return false }
        stored = data
        return true
    }

    func delete() -> Bool {
        use("delete")
        if deleteFails { return false }
        stored = nil
        return true
    }
}
