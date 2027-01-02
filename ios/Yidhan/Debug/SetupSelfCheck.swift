#if DEBUG
import SwiftUI
// Testable: the check reads the store and the server directly. Debug builds only.
@testable import YidhanCore
@testable import YidhanStore

/// Account setup with the suggested passphrase and the starter notes, run in the app on
/// the simulator: the real `AppSession`, the real `NoteSyncHost` and store on the
/// simulator's disk, the word list from the app bundle, an auth server and a notes
/// server held in memory. No socket, no request.
///
///     xcrun simctl launch --console-pty <device> com.yidhan.app -SetupSelfCheck
///
/// Each check prints `SETUP-SELF-CHECK PASS name` or `FAIL name: detail`. The last line
/// is `SETUP-SELF-CHECK DONE passed=N failed=M`, and the app exits with 1 if any failed.
/// With `-SetupSelfCheckShow` it stays open on the library afterwards, for a screenshot.
/// No suggestion, key or note text is printed.
struct SetupSelfCheckScreen: View {
    @State private var lines: [String] = []
    @State private var shown: AppSession?
    @State private var settings = AppSettings()

    var body: some View {
        if let shown {
            SessionRootView(session: shown, settings: settings)
        } else {
            List(lines, id: \.self) { Text(verbatim: $0).font(.caption2.monospaced()) }
                .task {
                    let check = SetupSelfCheck { line in
                        print(line)
                        lines.append(line)
                    }
                    let failed = await check.run()
                    if ProcessInfo.processInfo.arguments.contains("-SetupSelfCheckShow"), failed == 0, let session = check.lastSession {
                        shown = session
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(300))
                    exit(failed == 0 ? 0 : 1)
                }
        }
    }
}

@MainActor
final class SetupSelfCheck {
    static let user = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000005e9")!
    let log: (String) -> Void
    private var passed = 0
    private var failed = 0
    private(set) var lastSession: AppSession?

    init(log: @escaping (String) -> Void) { self.log = log }

    struct Failure: Error, CustomStringConvertible { let description: String }

    private func expect(_ condition: Bool, _ detail: String) throws {
        if !condition { throw Failure(description: detail) }
    }

    func run() async -> Int {
        let directory = FileManager.default.temporaryDirectory.appending(path: "setup-self-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        let auth = InMemoryAuthGateway(userId: Self.user)
        let notes = InMemorySyncServer(userId: Self.user)
        let realtime = InMemoryRealtime(userId: Self.user)
        let host = NoteSyncHost(
            testAccount: TestAccountSetting(userId: Self.user),
            directory: directory,
            makeParts: { _ in NoteSyncParts(server: notes, realtime: realtime, readSchema: { await notes.readSchemaVersion() }) },
            makeReachability: { ManualReachability() }
        )
        let session = AppSession(gateway: auth)
        session.attachSync(host)
        await session.start()
        var suggestion = ""

        await step("the bundled word list is the web's size") {
            try self.expect(PassphraseSuggestion.words.count == 1831, "\(PassphraseSuggestion.words.count) words")
        }
        await step("a new account reaches setup") {
            await session.signIn(email: "setup-self-check@example.invalid", password: "fake-password")
            try self.expect(session.screen == .setUp, "screen \(session.screen)")
        }
        await step("step 1 suggests six words that pass the policy; Another one draws again") {
            session.showSetupSuggestion()
            let first = try self.require(session.setupSuggestion, "no suggestion")
            try self.expect(PassphrasePolicy.validate(first) == nil, "fails the policy")
            try self.expect(first.split(separator: "-").count == 6, "not six words")
            session.anotherSetupSuggestion()
            suggestion = try self.require(session.setupSuggestion, "no second suggestion")
            try self.expect(suggestion != first, "the same twice")
        }
        await step("Continue asks for two of the words, and wrong ones write nothing") {
            await session.prepareSetupWithSuggestion()
            try self.expect(session.setupStep == .checkWords, "step \(session.setupStep)")
            try self.expect(session.setupRecoveryKey == nil, "a recovery key was made")
            await session.saveSetup(typedWords: ["fake", "words"])
            try self.expect(session.setupError == SetupCopy.wrongWords, "no error")
            try self.expect(auth.writeCount == 0, "\(auth.writeCount) writes")
        }
        await step("the right words save the setup and open the library, with no recovery key") {
            let words = suggestion.split(separator: "-").map(String.init)
            let positions = try self.require(session.setupWordPositions, "no positions")
            await session.saveSetup(typedWords: positions.map { words[$0].uppercased() + " " })
            try self.expect(session.screen == .unlocked, "screen \(session.screen)")
            try self.expect(auth.writeCount == 1, "\(auth.writeCount) writes")
            try self.expect(session.recoveryKeyState == .absent, "state \(session.recoveryKeyState)")
        }
        await step("the two starter notes are there, the welcome pinned") {
            let sync = try self.require(host.session, "no sync")
            let keys = try self.require(session.keyHolder.keys, "no keys")
            let local = try sync.store.localLibrary(keys: keys, keysUserId: Self.user)
            try self.expect(local.map(\.title).sorted() == StarterNotes.notes.map(\.title).sorted(), "\(local.count) notes")
            try self.expect(local.filter(\.pinned).map(\.title) == ["Welcome to Yidhan"], "pins differ")
        }
        await step("the sync engine sends them: two rows on the server, ciphertext only") {
            let sync = try self.require(host.session, "no sync")
            await sync.settle()
            await SyncLab.eventually { Set(notes.noteWrites).count == 2 }
            let ids = Set(notes.noteWrites)
            try self.expect(ids.count == 2, "\(ids.count) rows")
            let rows = ids.compactMap { notes.row($0) }
            try self.expect(rows.allSatisfy { ($0.title ?? "").isEmpty && ($0.content ?? "").isEmpty }, "plaintext on the server")
            await SyncLab.eventually { rows.contains { notes.row($0.id)?.pinned == true } }
            try self.expect(ids.compactMap { notes.row($0) }.filter { $0.pinned == true }.count == 1, "pin not on the server")
        }
        await step("locked, the suggested passphrase unlocks it, and nothing is seeded again") {
            let writesBefore = notes.noteWrites.count
            session.lock()
            try self.expect(session.screen == .locked, "screen \(session.screen)")
            try self.expect(session.setupSuggestion == nil, "suggestion survived the lock")
            await session.unlock(passphrase: suggestion)
            try self.expect(session.screen == .unlocked, "screen \(session.screen) after unlock")
            await session.loadLibrary()
            let sync = try self.require(host.session, "no sync")
            await sync.settle()
            let keys = try self.require(session.keyHolder.keys, "no keys")
            let local = try sync.store.localLibrary(keys: keys, keysUserId: Self.user)
            try self.expect(local.count == 2, "\(local.count) notes after unlock")
            try self.expect(notes.noteWrites.count == writesBefore, "written again")
            try self.expect(Set(notes.noteWrites).count == 2, "a third row")
        }
        await step("a recovery key made in Settings is saved in one write, and then there is one") {
            let writesBefore = auth.writeCount
            await session.recoveryKit.open(from: .settings)
            let key = try self.require(session.recoveryKit.recoveryKey, "no key: \(session.recoveryKit.error ?? "")")
            session.recoveryKit.keySaved()
            await session.recoveryKit.save(typed: key)
            try self.expect(session.recoveryKit.place == nil, "not saved: \(session.recoveryKit.error ?? "")")
            try self.expect(auth.writeCount == writesBefore + 1, "\(auth.writeCount - writesBefore) writes")
            try self.expect(session.recoveryKeyState == .present, "state \(session.recoveryKeyState)")
        }
        suggestion = ""
        lastSession = session
        log("SETUP-SELF-CHECK DONE passed=\(passed) failed=\(failed)")
        return failed
    }

    private func require<T>(_ value: T?, _ detail: String) throws -> T {
        guard let value else { throw Failure(description: detail) }
        return value
    }

    private func step(_ name: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            passed += 1
            log("SETUP-SELF-CHECK PASS \(name)")
        } catch {
            failed += 1
            log("SETUP-SELF-CHECK FAIL \(name): \(error)")
        }
    }
}

/// An auth server in memory with one account that has no salt and no vault: setup
/// writes to it, and unlock reads it back. Debug builds only.
final class InMemoryAuthGateway: AuthGateway, @unchecked Sendable {
    let userId: LowercaseUUID
    private let lock = NSLock()
    private var metadata: [String: JSONValue] = [:]
    private var signedIn = false
    private var writes = 0

    init(userId: LowercaseUUID) { self.userId = userId }

    var writeCount: Int { lock.withLock { writes } }

    func restoreSession() async throws -> SignedInUser? {
        lock.withLock { signedIn ? SignedInUser(id: userId) : nil }
    }

    func signIn(email: String, password: String) async throws -> SignedInUser {
        lock.withLock { signedIn = true }
        return SignedInUser(id: userId)
    }

    func signOut() async {
        lock.withLock { signedIn = false }
    }

    var metadataReader: any AccountMetadataReader { Store(gateway: self, mayWrite: { false }) }

    func metadataStore(for userId: LowercaseUUID, mayWrite: @escaping @Sendable () async -> Bool) -> (any AccountMetadataStore)? {
        userId == self.userId ? Store(gateway: self, mayWrite: mayWrite) : nil
    }

    func accountSetupStore(for userId: LowercaseUUID, mayWrite: @escaping @Sendable () async -> Bool) -> (any AccountMetadataStore)? {
        userId == self.userId ? Store(gateway: self, mayWrite: mayWrite) : nil
    }

    fileprivate func read() throws -> AccountMetadata {
        try lock.withLock {
            guard signedIn else { throw AuthGatewayError.sessionRejected }
            return AccountMetadata(userId: userId, metadata: metadata)
        }
    }

    /// As `updateUser({ data })`: each top-level key replaces that key whole.
    fileprivate func merge(_ patch: [String: JSONValue]) {
        lock.withLock {
            writes += 1
            for (key, value) in patch { metadata[key] = value }
        }
    }

    private struct Store: AccountMetadataStore {
        let gateway: InMemoryAuthGateway
        let mayWrite: @Sendable () async -> Bool

        func readAccount() async throws -> AccountMetadata { try gateway.read() }

        func writeMetadata(_ patch: [String: JSONValue]) async throws {
            guard await mayWrite() else { throw VaultProcedureError.discarded }
            gateway.merge(patch)
        }
    }
}
#endif
