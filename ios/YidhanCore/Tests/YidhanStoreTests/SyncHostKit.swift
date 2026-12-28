import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Shared by the 168-5 tests: the real `NoteSyncHost` and `NoteSyncSession` over the real
// store, transport, puller and `SupabaseNoteWriteServer`, against `FakeWriteServer`, with
// a fake realtime source, a fake network watch and a fake background task. No test opens
// a socket or reaches a real server. Every id, title and word here is made up.

/// A background task the test expires by hand.
@MainActor
final class FakeBackground: BackgroundTaskRunner {
    private(set) var begun = 0
    private(set) var ended: [Int] = []
    private var expirations: [Int: @MainActor () -> Void] = [:]
    private var next = 0

    var running: [Int] { expirations.keys.sorted() }

    func begin(expiration: @escaping @MainActor () -> Void) -> Int? {
        next += 1
        begun += 1
        expirations[next] = expiration
        return next
    }

    func end(_ token: Int) {
        ended.append(token)
        expirations[token] = nil
    }

    /// The system's time runs out for every task still running.
    func expireAll() {
        for (_, expire) in expirations { expire() }
    }
}

/// A network watch the test drives.
final class FakeReachability: NetworkReachability, @unchecked Sendable {
    private let lock = NSLock()
    private var onChange: (@Sendable (Bool) -> Void)?
    private(set) var stops = 0

    func start(_ onChange: @escaping @Sendable (Bool) -> Void) {
        lock.withLock { self.onChange = onChange }
    }

    func stop() {
        lock.withLock {
            onChange = nil
            stops += 1
        }
    }

    var isWatching: Bool { lock.withLock { onChange != nil } }

    func report(_ online: Bool) {
        let onChange = lock.withLock { self.onChange }
        onChange?(online)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// One test's world for the sync wiring: the fake server, a signed-in client, a key
/// holder and the host, with its own database folder.
@MainActor
final class HostHarness {
    let write: WriteHarness
    let directory = StoreTestKit.temporaryDirectory()
    let source = FakeRealtimeSource()
    let holder = VaultKeyHolder()
    let background = FakeBackground()
    let reachability = FakeReachability()
    let partsBuilt = Counter()
    let host: NoteSyncHost
    private(set) var localChanges = 0
    private(set) var refusals = 0

    /// The session's timers. Nothing fires until a test moves it.
    let clock = FakeSyncClock()

    init(
        testAccount: TestAccountSetting = Kit.testAccount,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        retryPolicy: RetryPolicy = .standard,
        liveUpdates: LiveUpdatesPolicy = .standard
    ) async throws {
        let write = try await WriteHarness.make()
        self.write = write
        let source = source, reachability = reachability, partsBuilt = partsBuilt
        host = NoteSyncHost(
            testAccount: testAccount,
            directory: directory,
            clientVersionGate: clientVersionGate,
            makeParts: { userId in
                partsBuilt.add()
                let server = try write.server(user: userId, testAccount: testAccount)
                let letters = try write.letters(user: userId, testAccount: testAccount)
                return NoteSyncParts(
                    server: server,
                    realtime: source,
                    readSchema: { await server.readSchemaVersion() },
                    readClientVersion: { await server.readMinIosVersion() },
                    letters: letters
                )
            },
            makeReachability: { reachability },
            background: background,
            retryPolicy: retryPolicy,
            clock: clock,
            liveUpdates: liveUpdates
        )
        host.onLocalChange = { [weak self] in self?.localChanges += 1 }
        host.onSessionRefused = { [weak self] in self?.refusals += 1 }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    var fake: FakeWriteServer { write.fake }
    var session: NoteSyncSession { host.session! }
    var store: LocalNoteDatabase { session.store }

    /// Holds the key and opens the vault, as an unlock does.
    @discardableResult
    func unlock(_ user: LowercaseUUID = Kit.testUser, key: MasterKey = Kit.key()) -> Bool {
        holder.hold(key, for: user)
        return host.vaultOpened(userId: user, keyHolder: holder)
    }

    /// Unlocks and waits for the first sync.
    func unlockAndSettle() async {
        #expect(unlock())
        await session.settle()
        await session.engine.realtimeSettled()
    }

    /// What `AppSession` does on lock: clear the key (its observers run first), then
    /// close the sync.
    func lock() {
        holder.clear()
        host.vaultClosing()
    }

    /// What `AppSession` does on sign-out: lock, then delete the local data.
    func signOut() {
        lock()
        host.clearLocalData()
    }

    /// Every file under the database folder.
    func files() -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { ($0 as? URL)?.path }
    }

    var restRequests: [WriteRequest] { fake.restRequests }
    var writeRequests: [WriteRequest] { fake.restRequests.filter { $0.method != "GET" } }

    /// A note another device saved: a real ciphertext under the test key.
    @discardableResult
    func serverNote(title: String = "Fake server title", html: String = "<p>Fake server words</p>", id: String = SyncKit.id()) throws -> String {
        let sealed = try write.encrypted(id, title: title, html: html)
        let stamp = fake.nextStamp()
        fake.put(FakeWriteServer.NoteRow(
            userId: Kit.testUser.value, id: id, createdAt: stamp, displayUpdatedAt: stamp, updatedAt: stamp,
            encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash
        ))
        return id
    }

    /// An autosaver for a note opened through the session, with its editor session.
    func editor(_ noteId: LowercaseUUID?) throws -> (NoteAutosaver, EditorSession, EditorNoteStore) {
        let opened = try #require(noteId.map { session.openNote($0, keys: Kit.key()) } ?? session.newNote())
        guard case .editable(let note) = opened.opening else { throw OpenFailure.notEditable }
        let editorSession = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let saver = NoteAutosaver(note: note, session: editorSession, store: opened.store, keys: { [holder] in holder.heldKeys }, scheduler: NeverScheduler())
        return (saver, editorSession, opened.store)
    }

    enum OpenFailure: Error { case notEditable }

    /// Waits up to two seconds for `condition`.
    func until(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

extension LocalNoteDatabase {
    var queueEntriesOrEmpty: [QueueEntryRow] { (try? queueEntries()) ?? [] }
}
