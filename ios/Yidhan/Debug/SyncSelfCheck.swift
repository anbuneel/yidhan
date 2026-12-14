#if DEBUG
import SwiftUI
import UIKit
// Testable: the lab holds and clears keys itself, as `AppSession` does. Debug builds
// only (this file is under `#if DEBUG`).
@testable import YidhanCore
@testable import YidhanStore

/// The sync wiring, run in the app on the simulator against a server held in memory
/// (168-5). `swift test` covers the rules against a fake PostgREST; this runs the app's
/// own pieces: `SyncedNotes`, the note screen model, a real `UITextView`, and the real
/// `NoteSyncHost` and store on the simulator's disk. No socket, no request.
///
///     xcrun simctl launch --console-pty <device> com.yidhan.app -SyncSelfCheck
///
/// Each check prints `SYNC-SELF-CHECK PASS name` or `FAIL name: detail`. The last line is
/// `SYNC-SELF-CHECK DONE passed=N failed=M`, and the app exits with 1 if any failed.
///
/// `-SyncGallery <state>` shows the real library and note screen over the same fake, for
/// screenshots: `library`, `note`, `conflict`, `behind`.
@MainActor
final class SyncLab {
    static let user = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168f5")!
    static let otherUser = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168f6")!

    let directory: URL
    let server = InMemorySyncServer(userId: SyncLab.user)
    let realtime = InMemoryRealtime(userId: SyncLab.user)
    let reachability = ManualReachability()
    let holder = VaultKeyHolder()
    let host: NoteSyncHost
    let keys: MasterKey
    private let built = PartsCounter()
    var partsBuilt: Int { built.value }

    final class PartsCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    /// `keys` is the lab's own copy, never held: the key holder wipes what it held at
    /// each lock, so every unlock holds a fresh copy.
    init(keys seed: MasterKey, testAccount: LowercaseUUID? = SyncLab.user) {
        keys = Self.copy(seed)
        directory = FileManager.default.temporaryDirectory.appending(path: "sync-self-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        let server = server, realtime = realtime, reachability = reachability, built = built
        host = NoteSyncHost(
            testAccount: TestAccountSetting(userId: testAccount),
            directory: directory,
            makeParts: { _ in
                built.add()
                return NoteSyncParts(server: server, realtime: realtime, readSchema: { await server.readSchemaVersion() })
            },
            makeReachability: { reachability }
        )
    }

    static func makeKeys() async throws -> MasterKey {
        try await Task.detached {
            try KeyDerivation.legacyMasterKey(passphrase: "fake sync self-check passphrase 168-5", salt: Data(repeating: 0x68, count: 16))
        }.value
    }

    static func copy(_ key: MasterKey) -> MasterKey {
        // A 64-byte copy of a 64-byte key cannot fail the length check.
        try! MasterKey(storage: try! key.storage.copy())
    }

    @discardableResult
    func unlock(as user: LowercaseUUID = SyncLab.user) -> Bool {
        holder.hold(Self.copy(keys), for: user)
        return host.vaultOpened(userId: user, keyHolder: holder)
    }

    /// As `AppSession` locks: the key is cleared (its observers run first), then the sync
    /// closes.
    func lock() {
        holder.clear()
        host.vaultClosing()
    }

    func signOut() {
        lock()
        host.clearLocalData()
    }

    var session: NoteSyncSession? { host.session }

    func files() -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { ($0 as? URL)?.lastPathComponent }
    }

    func library() async -> [LibraryNote] {
        (try? await host.localLibrary(keys: keys, userId: SyncLab.user, refresh: false).get()) ?? []
    }

    func cleanUp() {
        lock()
        try? FileManager.default.removeItem(at: directory)
    }

    /// One keystroke at a time at the end of the body, the way the keyboard sends it.
    static func type(_ text: String, in controller: NoteEditorController) {
        let view = controller.textView
        view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
        for character in text {
            let string = String(character)
            if controller.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: string) {
                view.insertText(string)
            }
        }
    }

    static func until(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

struct SyncSelfCheckScreen: View {
    @State private var lines: [String] = []

    var body: some View {
        List(lines, id: \.self) { Text(verbatim: $0).font(.caption2.monospaced()) }
            .task {
                let failed = await SyncSelfCheck { line in
                    print(line)
                    lines.append(line)
                }.run()
                try? await Task.sleep(for: .milliseconds(300))
                exit(failed == 0 ? 0 : 1)
            }
    }
}

@MainActor
struct SyncSelfCheck {
    let log: (String) -> Void

    private final class Tally { var passed = 0; var failed = 0 }
    private let tally = Tally()
    private struct Failure: Error, CustomStringConvertible { let description: String }

    func run() async -> Int {
        guard let keys = try? await SyncLab.makeKeys() else {
            log("SYNC-SELF-CHECK FAIL keys: could not derive the fake key")
            return 1
        }
        await check("another account gets no file, no parts and no request", keys, anotherAccount)
        await check("a new note saves here, syncs, and says Synced only once confirmed", keys, newNote)
        await check("an edit made offline waits, then lands once on reconnect", keys, offlineEdit)
        await check("another device's edit reaches a clean editor by realtime", keys, realtimeEdit)
        await check("edits on both sides keep both; resolving sends the choice", keys, bothSides)
        await check("a lock mid-sync sends nothing after it", keys, lockMidSync)
        await check("sign-out mid-flush leaves no file, no queue and no key", keys, signOutMidFlush)
        log("SYNC-SELF-CHECK DONE passed=\(tally.passed) failed=\(tally.failed)")
        return tally.failed
    }

    private func check(_ name: String, _ keys: MasterKey, _ body: (SyncLab) async throws -> String?) async {
        let lab = SyncLab(keys: keys)
        do {
            let note = try await body(lab)
            tally.passed += 1
            log("SYNC-SELF-CHECK PASS \(name)" + (note.map { " (\($0))" } ?? ""))
        } catch {
            tally.failed += 1
            log("SYNC-SELF-CHECK FAIL \(name): \(error)")
        }
        lab.cleanUp()
    }

    private func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw Failure(description: message()) }
    }

    private func open(_ lab: SyncLab) async throws -> (NoteSyncSession, SyncedNotes) {
        try expect(lab.unlock(), "the test account did not open")
        guard let session = lab.session else { throw Failure(description: "no session") }
        await session.settle()
        return (session, SyncedNotes(session: session, keyHolder: lab.holder))
    }

    private func newEditor(_ notes: SyncedNotes) throws -> (LowercaseUUID, NoteScreenModel, NoteEditorController) {
        guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else {
            throw Failure(description: "no new note")
        }
        return (id, model, controller)
    }

    // MARK: Checks

    private func anotherAccount(_ lab: SyncLab) async throws -> String? {
        try expect(!lab.unlock(as: SyncLab.otherUser), "another account opened")
        lab.host.appBecameActive()
        lab.host.appEnteredBackground()
        try? await Task.sleep(for: .milliseconds(50))
        try expect(lab.session == nil, "a session exists")
        try expect(lab.partsBuilt == 0, "parts were built")
        try expect(lab.files().isEmpty, "files: \(lab.files())")
        try expect(lab.server.requestCount == 0, "requests: \(lab.server.requestCount)")
        try expect(lab.realtime.subscribeCount == 0, "a socket was opened")
        return nil
    }

    private func newNote(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let gate = lab.server.hold(.write)
        let (id, model, controller) = try newEditor(notes)
        SyncLab.type("Fake new words", in: controller)
        try expect(model.flush(.debounce), "the save failed")
        notes.storeChanged()
        try expect(!model.serverConfirmed, "Synced before the push")
        await gate.untilArrived()
        notes.storeChanged()
        try expect(!model.serverConfirmed, "Synced before the server answered")
        gate.open()
        await session.settle()
        notes.storeChanged()
        try expect(model.serverConfirmed, "not Synced after the server confirmed")
        let status = NoteSaveCopy.status(model.autosaver!.state, holdsUnsavedWords: false, serverConfirmed: model.serverConfirmed)
        try expect(status == NoteSaveCopy.synced, "status \(status ?? "nil")")
        try expect(lab.server.row(id.value) != nil, "no server row")
        return "status line: \(status ?? "")"
    }

    private func offlineEdit(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let (id, model, controller) = try newEditor(notes)
        SyncLab.type("Fake first", in: controller)
        model.flush(.debounce)
        await session.settle()
        let writesBefore = lab.server.noteWrites.filter { $0 == id.value }.count

        lab.reachability.report(false)
        lab.server.isOffline = true
        await SyncLab.until { session.isOffline }
        SyncLab.type(" and offline", in: controller)
        model.flush(.debounce)
        await session.settle()
        let pending = await lab.library().first { $0.id == id }
        try expect(pending?.syncState == .pending, "not pending offline: \(String(describing: pending?.syncState))")
        notes.storeChanged()
        try expect(!model.serverConfirmed, "Synced while offline")

        lab.server.isOffline = false
        lab.reachability.report(true)
        await SyncLab.until { session.isSyncing }
        await session.settle()
        notes.storeChanged()
        try expect(model.serverConfirmed, "not Synced after reconnect")
        let writes = lab.server.noteWrites.filter { $0 == id.value }.count - writesBefore
        try expect(writes == 1, "the offline edit was written \(writes) times")
        return "offline edit written once on reconnect"
    }

    private func realtimeEdit(_ lab: SyncLab) async throws -> String? {
        let id = UUID().uuidString.lowercased()
        try lab.server.otherDeviceSaves(id, title: "Fake title", html: "<p>Fake start</p>", keys: lab.keys)
        let (session, notes) = try await open(lab)
        await session.engine.realtimeSettled()
        try expect(lab.realtime.isOpen, "realtime is not open")
        guard let noteId = LowercaseUUID(id), let model = notes.model(for: noteId), let controller = model.controller else {
            throw Failure(description: "the pulled note did not open")
        }
        let row = try lab.server.otherDeviceSaves(id, title: "Fake title", html: "<p>Fake from the other device</p>", keys: lab.keys)
        lab.realtime.send(.noteUpserted(row))
        await session.engine.settle()
        notes.storeChanged()
        let html = NoteHTMLSerializer.serializeForSave(controller.session.document)
        try expect(html == "<p>Fake from the other device</p>", "the editor shows \(html)")
        try expect(model.autosaver?.holdsUnsavedWords == false, "the replaced copy reads as unsaved")
        try expect(model.serverConfirmed, "the adopted copy is not Synced")
        // The next edit is a plain update over the adopted copy.
        SyncLab.type(" plus mine", in: controller)
        model.flush(.debounce)
        await session.settle()
        try expect(lab.session?.storedNote(noteId)?.syncStatus == "synced", "the next edit did not sync")
        return nil
    }

    private func bothSides(_ lab: SyncLab) async throws -> String? {
        let id = UUID().uuidString.lowercased()
        try lab.server.otherDeviceSaves(id, title: "Fake title", html: "<p>Fake start</p>", keys: lab.keys)
        let (session, notes) = try await open(lab)
        guard let noteId = LowercaseUUID(id), let model = notes.model(for: noteId), let controller = model.controller else {
            throw Failure(description: "the pulled note did not open")
        }
        SyncLab.type(" fake mine", in: controller)
        let row = try lab.server.otherDeviceSaves(id, title: "Fake title", html: "<p>Fake theirs</p>", keys: lab.keys)
        lab.realtime.send(.noteUpserted(row))
        await session.engine.settle()
        notes.storeChanged()
        let onScreen = NoteHTMLSerializer.serializeForSave(controller.session.document)
        try expect(onScreen == "<p>Fake start fake mine</p>", "unsaved words were replaced: \(onScreen)")
        model.flush(.debounce)
        await session.settle()
        try expect(notes.isConflict(noteId), "no conflict recorded")
        // The screen of a note in conflict is closed and dropped, never flushed again.
        notes.storeChanged()
        try expect(model.isClosed, "the conflicted note's screen stayed open")
        let marked = await lab.library().first { $0.id == noteId }
        try expect(marked?.syncState == .conflict, "the library shows no conflict")
        try expect(lab.server.row(id)?.contentHash == row.contentHash, "the other device's words were replaced on the server")

        guard let preview = try session.conflictPreview(noteId: noteId, keys: lab.keys), let token = preview.token else {
            throw Failure(description: "no conflict preview")
        }
        try await session.resolveConflict(noteId: noteId, choice: .local, expected: token, keys: lab.keys)
        await session.settle()
        try expect(!notes.isConflict(noteId), "still in conflict")
        guard let server = lab.server.row(id), let payload = server.encryptedPayload, let iv = server.encryptionIv else {
            throw Failure(description: "no server row")
        }
        let words = try NoteCipher.decrypt(ciphertext: payload, iv: iv, noteId: noteId, userId: SyncLab.user, keys: lab.keys)
        try expect(words.content == "<p>Fake start fake mine</p>", "the server holds \(words.content)")
        let library = await lab.library()
        try expect(library.count == 2, "the other version was not kept as a copy: \(library.count) notes")
        return "kept this device's version; the other is a copy"
    }

    private func lockMidSync(_ lab: SyncLab) async throws -> String? {
        let (session, _) = try await open(lab)
        try lab.server.otherDeviceSaves(UUID().uuidString.lowercased(), title: "Fake", html: "<p>Fake</p>", keys: lab.keys)
        let gate = lab.server.hold(.pull)
        lab.host.appBecameActive()
        await gate.untilArrived()
        let before = lab.server.requestCount
        lab.lock()
        gate.open()
        await session.settle()
        try? await Task.sleep(for: .milliseconds(200))
        try expect(lab.server.requestCount == before, "requests after the lock: \(lab.server.requestCount - before)")
        try expect(session.isClosed && session.syncStopped, "the session still runs")
        try expect(!lab.realtime.isOpen, "realtime is still open")
        try expect(lab.holder.isEmpty, "a key is still held")
        try expect(lab.host.session == nil, "the host still holds the session")
        // The page answered after the lock was not applied. Offline, so the next unlock
        // pulls nothing either.
        lab.server.isOffline = true
        try expect(lab.unlock(), "no reopen")
        await lab.session?.settle()
        let counts = try lab.session?.store.counts()
        try expect(counts?.notes == 0, "the page held at the lock was applied: \(counts?.notes ?? -1) notes")
        return nil
    }

    private func signOutMidFlush(_ lab: SyncLab) async throws -> String? {
        let (_, notes) = try await open(lab)
        let (_, model, controller) = try newEditor(notes)
        let gate = lab.server.hold(.write)
        SyncLab.type("Fake canary words 168-5", in: controller)
        model.flush(.debounce)
        await gate.untilArrived()
        SyncLab.type(" and more", in: controller)
        lab.signOut()
        gate.open()
        try? await Task.sleep(for: .milliseconds(200))
        try expect(notes.isRetired, "the open screens outlived the key")
        try expect(lab.files().isEmpty, "files left: \(lab.files())")
        try expect(lab.holder.isEmpty, "a key is still held")
        try expect(lab.host.session == nil, "a session is still open")
        // The next account starts empty.
        try expect(lab.unlock(), "no reopen")
        await lab.session?.settle()
        let counts = try lab.session?.store.counts()
        try expect(counts?.queue == 0, "queue rows: \(counts?.queue ?? -1)")
        return nil
    }
}

/// The real library and note screen over the in-memory server, for screenshots.
struct SyncGallery: View {
    let state: String
    @State private var lab: SyncLab?
    @State private var notes: SyncedNotes?
    @State private var list: [LibraryNote] = []
    @State private var path: [LowercaseUUID] = []
    @State private var search: LibrarySearch?

    static var requestedState: String? { EditorGallery.argument(after: "-SyncGallery") }

    var body: some View {
        Group {
            if let notes, let search, let session = lab?.session {
                LibraryScreen(
                    state: .loaded(notes: list, refreshFailure: nil),
                    isRefreshing: false,
                    now: Date(),
                    noteForReading: { _ in nil },
                    onLoad: {},
                    onLock: {},
                    onSignOut: {},
                    search: search,
                    sync: LibrarySyncActions(
                        onNewNote: { notes.newNote() },
                        destination: { id in AnyView(SyncedNoteDestination(notes: notes, noteId: id, keys: { [lab] in lab?.keys })) },
                        databaseBehind: session.databaseBehind,
                        onCheckAgain: {}
                    ),
                    initialPath: path
                )
            } else {
                LibraryLoadingView()
            }
        }
        .task { await build() }
    }

    private func build() async {
        guard let keys = try? await SyncLab.makeKeys() else { return }
        let lab = SyncLab(keys: keys)
        if state == "behind" { lab.server.schemaVersion = 0 }
        let other = try? await Task.detached {
            try KeyDerivation.legacyMasterKey(passphrase: "another fake gallery passphrase", salt: Data(repeating: 0x69, count: 16))
        }.value
        let synced = UUID().uuidString.lowercased()
        let conflicted = UUID().uuidString.lowercased()
        _ = try? lab.server.otherDeviceSaves(synced, title: "Fake grocery list", html: "<p>Fake lentils, fake rice, fake lemons.</p>", keys: keys)
        _ = try? lab.server.otherDeviceSaves(conflicted, title: "Fake trip plan", html: "<p>Fake first day by the sea.</p>", keys: keys)
        if let other { _ = try? lab.server.otherDeviceSaves(UUID().uuidString.lowercased(), title: "Fake", html: "<p>Fake</p>", keys: other) }
        guard lab.unlock(), let session = lab.session else { return }
        await session.settle()
        let notes = SyncedNotes(session: session, keyHolder: lab.holder)
        if state != "behind", let conflictId = LowercaseUUID(conflicted),
           let model = notes.model(for: conflictId), let controller = model.controller {
            SyncLab.type(" Fake second day inland.", in: controller)
            if let row = try? lab.server.otherDeviceSaves(conflicted, title: "Fake trip plan", html: "<p>Fake first day on the hills.</p>", keys: keys) {
                lab.realtime.send(.noteUpserted(row))
            }
            await session.engine.settle()
            model.flush(.debounce)
            notes.closed(conflictId)
            await session.settle()
            // A note written offline: saved here, not synced yet.
            lab.server.isOffline = true
            if let (id, model, controller) = try? newNote(notes) {
                SyncLab.type("Fake words written offline.", in: controller)
                model.titleView.text = "Fake offline note"
                model.commitComposition()
                model.flush(.debounce)
                notes.closed(id)
            }
            await session.settle()
        }
        self.list = await lab.library()
        self.search = LibrarySearch.gallery(notes: list, query: "")
        switch state {
        case "note": path = LowercaseUUID(synced).map { [$0] } ?? []
        case "conflict": path = LowercaseUUID(conflicted).map { [$0] } ?? []
        default: break
        }
        self.notes = notes
        self.lab = lab
    }

    private func newNote(_ notes: SyncedNotes) throws -> (LowercaseUUID, NoteScreenModel, NoteEditorController)? {
        guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else { return nil }
        return (id, model, controller)
    }
}
#endif
