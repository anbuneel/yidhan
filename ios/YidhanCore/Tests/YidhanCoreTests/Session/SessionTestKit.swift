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

    var notePuller: (any NotePuller)? { puller }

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
        let number = lock.withLock { readCount += 1; return readCount }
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
        }
        guard let store else { throw AuthGatewayError.sessionRejected }
        let account = try await store.readAccount()
        if let gateAfterRead { await gateAfterRead.pass() }
        return account
    }
}

extension VaultVectors.Account {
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
    let gateway = FakeAuthGateway()
    let clock = TestClock()
    /// Every unlock result the real procedure returned, kept so a test can check that a
    /// key the session dropped was wiped.
    let unlocks = UnlockRecorder()
    /// Answers the session's library pulls. Empty until a test gives it rows.
    let puller = FakeNotePuller()
    let session: AppSession
    let accounts: [String: VaultVectors.Account]
    let stores: [String: FakeAccountStore]

    init(accounts names: [String]) {
        var accounts: [String: VaultVectors.Account] = [:]
        var stores: [String: FakeAccountStore] = [:]
        for name in names {
            let account = Fixtures.web.vault.account(name)
            let store = account.store
            accounts[name] = account
            stores[name] = store
            gateway.add(email: account.email, password: VaultVectors.Account.password, store: store)
        }
        self.accounts = accounts
        self.stores = stores
        gateway.puller = puller
        let unlocks = unlocks
        session = AppSession(gateway: gateway, now: clock.now) { passphrase, reader in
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
