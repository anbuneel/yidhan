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
/// screenshots: `library`, `note`, `conflict`, `behind`; and for 172-1 `tags` (tags and a
/// pinned note), `filter`, `filter-empty`, `tag-editor`, `tag-picker`, `faded`,
/// `faded-delete`; for issue 353 `kept-library`, `kept-note`, `kept-sheet`; and the
/// sync line: `line-blocked`, `line-retrying`, `line-reconnect`, `line-offline`,
/// `line-pending` (after 30 seconds), `line-behind`; and pull to refresh, where each pull
/// runs a real sync whose notes read waits 3 seconds and the console logs each sync:
/// `pull-library`, `pull-short`, `pull-empty`, `pull-failed`, `pull-search`,
/// `pull-filter-empty`, `pull-faded`.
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
    /// `letters`: a `note_shares` table for the session. Nil, as in most checks, means
    /// no letters and no share control.
    /// `switchOff`: read the editing switch as off, as a build with it off would.
    init(keys seed: MasterKey, testAccount: LowercaseUUID? = SyncLab.user, switchOff: Bool = false, retryPolicy: RetryPolicy = .standard, liveUpdates: LiveUpdatesPolicy = .standard, letters: (any LetterServer)? = nil) {
        keys = Self.copy(seed)
        directory = FileManager.default.temporaryDirectory.appending(path: "sync-self-check-\(UUID().uuidString)", directoryHint: .isDirectory)
        let server = server, realtime = realtime, reachability = reachability, built = built
        host = NoteSyncHost(
            testAccount: switchOff ? TestAccountSetting(userId: testAccount).withSwitchOff : TestAccountSetting(userId: testAccount),
            directory: directory,
            makeParts: { _ in
                built.add()
                return NoteSyncParts(server: server, realtime: realtime, readSchema: { await server.readSchemaVersion() }, letters: letters)
            },
            makeReachability: { reachability },
            retryPolicy: retryPolicy,
            liveUpdates: liveUpdates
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

    /// Waits up to 20 seconds, for checks that wait out retry delays.
    static func eventually(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<2000 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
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
    struct Failure: Error, CustomStringConvertible { let description: String }

    func run() async -> Int {
        guard let keys = try? await SyncLab.makeKeys() else {
            log("SYNC-SELF-CHECK FAIL keys: could not derive the fake key")
            return 1
        }
        // The editing switch is on. With it read as off, another account still gets
        // nothing; with it on, an account that is not the test account edits and syncs.
        await check("switch off: another account gets no file, no parts and no request", keys, switchOff: true, anotherAccount)
        await check("switch on: with no test account set, the account saves and syncs", keys, testAccount: nil, newNote)
        await check("a new note saves here, syncs, and says Synced only once confirmed", keys, newNote)
        await check("an edit made offline waits, then lands once on reconnect", keys, offlineEdit)
        await check("another device's edit reaches a clean editor by realtime", keys, realtimeEdit)
        await check("edits on both sides keep both; resolving sends the choice", keys, bothSides)
        await check("a lock mid-sync sends nothing after it", keys, lockMidSync)
        await check("sign-out mid-flush leaves no file, no queue and no key", keys, signOutMidFlush)
        await check("pin, trash, restore and delete each reach the server once and survive a pull", keys, pinTrashRestoreDelete)
        await check("a tag made offline with its link syncs in order and survives a pull", keys, offlineTag)
        await check("a trash from the note screen saves and closes it first", keys, trashFromNoteScreen)
        await check("a note trashed on another device closes its idle screen", keys, trashedElsewhere)
        await check("a save that fails at a lock is kept, offered and restored", keys, keptAtLock)
        await check("a save that fails at an auto-lock is kept, offered and restored", keys, keptAtAutoLock)
        await check("a save that fails in the background is kept through a kill", keys, keptAtBackgroundThenKill)
        await check("a draft that cannot be written never stops the lock", keys, lockWithADraftThatCannotBeWritten)
        await check("of two drafts, the one chosen is the one restored", keys, twoDraftsRestoreTheChosenOne)
        await check("a draft with no base is never restored over a later save", keys, aDraftWithNoBaseIsNotRestoredOverALaterSave)
        await check("a blocked write shows the line; one retry lands it and the line goes", keys, retryBlockedWrite)
        // A short retry delay, so a waiting entry is sent again within the check.
        await check("172-1: a blocked delete and the tag create waiting on it land after one retry", keys, policy: RetryPolicy(baseMilliseconds: 20, maxMilliseconds: 20), retryBlockedTagDelete)
        // Short timers, so the timed pull and the retry run within the check.
        await check("live updates off: the timed pull brings the change, the retry clears the flag", keys, liveUpdates: LiveUpdatesSelfCheck.shortTimers, liveUpdatesFallback)
        await check("a live letter's expiry changes; the same link opens; the letter ends", keys, letterExpiry)
        log("SYNC-SELF-CHECK DONE passed=\(tally.passed) failed=\(tally.failed)")
        return tally.failed
    }

    private func check(_ name: String, _ keys: MasterKey, testAccount: LowercaseUUID? = SyncLab.user, switchOff: Bool = false, policy: RetryPolicy = .standard, liveUpdates: LiveUpdatesPolicy = .standard, _ body: (SyncLab) async throws -> String?) async {
        let lab = SyncLab(keys: keys, testAccount: testAccount, switchOff: switchOff, retryPolicy: policy, liveUpdates: liveUpdates)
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

    func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw Failure(description: message()) }
    }

    func open(_ lab: SyncLab) async throws -> (NoteSyncSession, SyncedNotes) {
        try expect(lab.unlock(), "the account did not open")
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

extension SyncSelfCheck {
    // MARK: 172-1

    private func syncedNote(_ lab: SyncLab, _ session: NoteSyncSession, title: String) async throws -> LowercaseUUID {
        let id = UUID().uuidString.lowercased()
        try lab.server.otherDeviceSaves(id, title: title, html: "<p>Fake words</p>", keys: lab.keys)
        await session.syncAndWait()
        guard let noteId = LowercaseUUID(id), session.storedNote(noteId) != nil else { throw Failure(description: "the note did not pull") }
        return noteId
    }

    private func writes(_ lab: SyncLab, _ id: LowercaseUUID) -> Int {
        lab.server.noteWrites.filter { $0 == id.value }.count
    }

    private func pinTrashRestoreDelete(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let id = try await syncedNote(lab, session, title: "Fake pin")
        let actions = notes.actions
        var steps: [String] = []

        func step(_ name: String, _ act: () -> Bool, _ server: (ServerNoteRow?) -> Bool) async throws {
            let before = writes(lab, id)
            try expect(act(), "\(name) changed nothing")
            await session.settle()
            try expect(writes(lab, id) - before == 1, "\(name) wrote \(writes(lab, id) - before) times")
            await session.syncAndWait()
            try expect(server(lab.server.row(id.value)), "\(name) is not on the server")
            let queued = (try? session.store.counts().queue) ?? -1
            try expect(queued == 0, "\(name) left the queue: \(queued)")
            steps.append(name)
        }

        try await step("pin", { actions.setPinned(noteId: id, pinned: true) }, { $0?.pinned == true })
        try expect(session.storedNote(id)?.pinned == true, "the pin did not survive the pull")
        try await step("trash", { actions.moveToTrash(noteId: id) }, { $0?.deletedAt != nil })
        try expect(await lab.library().allSatisfy { $0.id != id }, "the trashed note is in the library")
        actions.loadFaded()
        guard case .loaded(let faded) = actions.faded, let note = faded.first(where: { $0.id == id }) else {
            throw Failure(description: "not in the faded view")
        }
        try await step("restore", { actions.restore(note) }, { $0?.deletedAt == nil })
        try expect(await lab.library().contains { $0.id == id }, "the restored note is not in the library")
        try await step("trash again", { actions.moveToTrash(noteId: id) }, { $0?.deletedAt != nil })
        actions.loadFaded()
        guard case .loaded(let again) = actions.faded, let trashed = again.first(where: { $0.id == id }) else {
            throw Failure(description: "not in the faded view again")
        }
        try await step("delete", { actions.deletePermanently(trashed) }, { $0 == nil })
        try expect(session.storedNote(id) == nil, "the deleted note came back on the pull")
        actions.closeFaded()
        return steps.joined(separator: ", ") + ": one write each"
    }

    private func offlineTag(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let id = try await syncedNote(lab, session, title: "Fake tagged")
        lab.reachability.report(false)
        lab.server.isOffline = true
        await SyncLab.until { session.isOffline }
        guard case .success(let tag) = notes.actions.createTag(named: "Fake journal") else { throw Failure(description: "the tag was refused") }
        try expect(notes.actions.toggleTag(tag.id, onNote: id), "the link was not made")
        await session.settle()
        try expect(lab.server.tagAndLinkWrites.isEmpty, "sent while offline")

        lab.server.isOffline = false
        lab.reachability.report(true)
        await SyncLab.until { session.isSyncing }
        await session.settle()
        let order = lab.server.tagAndLinkWrites
        try expect(order == ["POST tags", "POST note_tags"], "order: \(order)")
        try expect(lab.server.hasLink(noteId: id.value, tagId: tag.id), "no link on the server")
        await session.syncAndWait()
        let shown = await lab.library().first { $0.id == id }?.tags.map(\.name)
        try expect(shown == ["Fake journal"], "after the pull the note shows \(shown ?? [])")
        return order.joined(separator: " then ")
    }

    private func trashFromNoteScreen(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let id = try await syncedNote(lab, session, title: "Fake open")
        guard let model = notes.model(for: id), let controller = model.controller else { throw Failure(description: "did not open") }
        var closed = false
        model.onClose = { closed = true }
        SyncLab.type(" and last words", in: controller)
        try expect(notes.actions.moveToTrash(noteId: id), "the trash did not happen")
        try expect(closed && model.isClosed, "the screen stayed open")
        await session.settle()
        guard let row = lab.server.row(id.value), let payload = row.encryptedPayload, let iv = row.encryptionIv else {
            throw Failure(description: "no server row")
        }
        try expect(row.deletedAt != nil, "not trashed on the server")
        let words = try NoteCipher.decrypt(ciphertext: payload, iv: iv, noteId: id, userId: SyncLab.user, keys: lab.keys)
        try expect(words.content == "<p>Fake words and last words</p>", "the server holds \(words.content)")
        try expect(session.storedNote(id)?.syncStatus == "synced", "status \(session.storedNote(id)?.syncStatus ?? "nil")")
        return "saved, closed, then trashed"
    }

    private func trashedElsewhere(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let id = try await syncedNote(lab, session, title: "Fake elsewhere")
        guard let model = notes.model(for: id) else { throw Failure(description: "did not open") }
        var closed = false
        model.onClose = { closed = true }
        // Another device pins it: the screen stays.
        guard var row = lab.server.row(id.value) else { throw Failure(description: "no row") }
        row.pinned = true
        lab.server.replace(row)
        await session.syncAndWait()
        notes.storeChanged()
        try expect(!closed, "a pin from another device closed the screen")
        // A second open note with a word still being composed (marked text).
        let busy = try await syncedNote(lab, session, title: "Fake composing")
        guard let busyModel = notes.model(for: busy), let busyController = busyModel.controller else { throw Failure(description: "did not open") }
        var busyClosed = false
        busyModel.onClose = { busyClosed = true }
        let view = busyController.textView
        view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
        view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0))
        try expect(view.markedTextRange != nil, "no marked text")
        // Then another device trashes both: the idle screen closes, as on the web; the
        // composing one stays.
        row.deletedAt = "2026-12-14T03:59:00.000000+00:00"
        lab.server.replace(row)
        guard var busyRow = lab.server.row(busy.value) else { throw Failure(description: "no row") }
        busyRow.deletedAt = "2026-12-14T03:59:00.000000+00:00"
        lab.server.replace(busyRow)
        await session.syncAndWait()
        notes.storeChanged()
        try expect(closed, "the screen of a note trashed elsewhere stayed open")
        try expect(!busyClosed && view.markedTextRange != nil, "a screen with a word being composed was closed")
        return "idle screen closed; composing screen kept"
    }
}

extension SyncSelfCheck {
    /// "Retry blocked changes": the server refuses a new note's create, so it blocks;
    /// the line says so; the server takes writes again; one retry lands it.
    func retryBlockedWrite(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let status = notes.status
        try expect(status.line == .hidden, "a line before anything was queued: \(status.line)")
        lab.server.refusesWrites = true
        guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else {
            throw Failure(description: "no new note")
        }
        SyncLab.type("Fake words the server refused", in: controller)
        try expect(model.flush(.debounce), "the save failed")
        await session.settle()
        await SyncLab.until { status.line.offersRetry }
        let shown = status.line.text ?? ""
        try expect(shown == "1 change blocked: The server refused this change. It needs attention from the app owner.", "line: \(shown)")
        try expect(lab.server.row(id.value) == nil, "the refused note is on the server")

        lab.server.refusesWrites = false
        let outcome = await status.retry()
        try expect(outcome == .sent(retried: 1, blockedAgain: 0), "outcome \(outcome)")
        try expect(lab.server.row(id.value) != nil, "the note did not land")
        try expect(lab.server.noteWrites.filter { $0 == id.value }.count == 1, "writes: \(lab.server.noteWrites)")
        try expect(status.line == .hidden, "the line stayed: \(status.line)")
        return "line: \(shown)"
    }

    /// 172-1: a tag delete on this device has run out of retries, and a new tag with the
    /// same name waits on it. One retry lands both, the delete first; the link stays.
    func retryBlockedTagDelete(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let status = notes.status
        let noteId = LowercaseUUID(UUID().uuidString.lowercased())!
        try lab.server.otherDeviceSaves(noteId.value, title: "Fake tagged", html: "<p>Fake words</p>", keys: lab.keys)
        await session.syncAndWait()
        guard case .success(let old) = notes.actions.createTag(named: "Fake work") else { throw Failure(description: "no tag") }
        await session.settle()
        try expect(lab.server.tagRow(old.id) != nil, "the first tag did not land")

        lab.reachability.report(false)
        await SyncLab.until { session.networkOffline }
        try expect(notes.actions.deleteTag(old), "the delete was refused")
        try await session.store.queue.write { db in
            try db.execute(sql: "UPDATE syncQueue SET status = 'blocked', retryCount = 5, lastError = '[42501] Fake refusal', blockedAt = ? WHERE entityType = 'tag' AND operation = 'delete'", arguments: [LocalNoteDatabase.milliseconds(Date())])
        }
        guard case .success(let new) = notes.actions.createTag(named: "Fake work") else { throw Failure(description: "no second tag") }
        try expect(notes.actions.toggleTag(new.id, onNote: noteId), "the link was not made")
        lab.reachability.report(true)
        await SyncLab.eventually { status.queue.blocked == 3 && status.queue.pending == 0 && !session.isSyncing }
        try expect(status.queue.blocked == 3, "blocked \(status.queue)")
        let before = status.line.text ?? ""
        let writesBefore = lab.server.tagAndLinkWrites.count

        let outcome = await status.retry()
        try expect(outcome == .sent(retried: 3, blockedAgain: 0), "outcome \(outcome)")
        // The create may wait once more for the delete; the retry timer sends it.
        await SyncLab.eventually { ((try? session.store.queueEntries().isEmpty) ?? false) && !session.isSyncing }
        let order = Array(lab.server.tagAndLinkWrites.dropFirst(writesBefore))
        try expect(lab.server.tagRow(old.id) == nil, "the old tag is still on the server")
        try expect(lab.server.tagRow(new.id)?.name == "Fake work", "the new tag did not land")
        try expect(lab.server.hasLink(noteId: noteId.value, tagId: new.id), "the link was lost")
        guard let deleteAt = order.firstIndex(of: "DELETE tags"), let createAt = order.lastIndex(of: "POST tags"), deleteAt < createAt else {
            throw Failure(description: "order: \(order)")
        }
        try expect(status.line == .hidden, "line \(status.line)")
        return "before: \(before); then \(order.joined(separator: ", "))"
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
    @State private var library: Library?

    static var requestedState: String? { EditorGallery.argument(after: "-SyncGallery") }

    var body: some View {
        Group {
            if let notes, let search, let session = lab?.session {
                LibraryScreen(
                    state: state == "pull-failed" ? .failed(.offline) : .loaded(notes: list, refreshFailure: nil),
                    isRefreshing: false,
                    now: Date(),
                    noteForReading: { _ in nil },
                    onLoad: { if Self.pullStates.contains(state) { await pull(session) } },
                    onLock: {},
                    onSignOut: {},
                    search: library?.search ?? search,
                    sync: LibrarySyncActions(
                        onNewNote: { notes.newNote() },
                        destination: { id in AnyView(SyncedNoteDestination(notes: notes, noteId: id, keys: { [lab] in lab?.keys })) },
                        databaseBehind: session.databaseBehind,
                        onCheckAgain: {},
                        actions: library == nil ? nil : notes.actions,
                        status: notes.status,
                        keptDrafts: notes.keptDrafts
                    ),
                    tagFilter: library.map { library in
                        LibraryTagFilter(
                            tags: notes.actions.tags,
                            selected: library.selectedTagIds,
                            visibleNotes: library.visibleNotes,
                            toggle: { library.toggleTagFilter($0) },
                            clear: { library.clearTagFilter() },
                            prune: { library.pruneTagFilter(to: $0) }
                        )
                    },
                    initialPath: path
                )
                .sheet(isPresented: .constant(sheet != nil)) { gallerySheet(notes.actions) }
                .onChange(of: session.isSyncing) { _, syncing in
                    if Self.pullStates.contains(state) { galleryLog("SYNC-GALLERY \(syncing ? "sync started" : "sync ended") full=\(session.fullSyncRuns) finished=\(session.fullSyncsFinished)") }
                }
            } else {
                LibraryLoadingView()
            }
        }
        .task { await build() }
    }

    private func build() async {
        guard let keys = try? await SyncLab.makeKeys() else { return }
        let lab = SyncLab(keys: keys)
        if Self.pullStates.contains(state) {
            await buildPull(lab)
            return
        }
        if Self.lineStates.contains(state) {
            await buildLine(lab)
            return
        }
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
        var notes = SyncedNotes(session: session, keyHolder: lab.holder)
        // Before the offline note below: these pull and sync while the fake is online.
        if Self.tagStates.contains(state) { await buildTags(lab, session, notes) }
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
        if KeptDraftGallery.states.contains(state), let id = LowercaseUUID(synced),
           let again = await KeptDraftGallery.prepare(lab, notes: notes, noteId: id) {
            notes = again
        }
        self.list = await lab.library()
        self.search = LibrarySearch.gallery(notes: list, query: "")
        if Self.tagStates.contains(state) {
            let library = Library()
            library.finishLoad(library.beginLoad(), with: .success(list))
            if state == "filter" || state == "filter-empty", let tag = notes.actions.tags.first(where: { $0.name == "Fake journal" }) {
                library.toggleTagFilter(tag.id)
                if state == "filter-empty" { library.search.setQuery("zebra") }
            }
            self.library = library
        }
        switch state {
        case "note", "kept-note": path = LowercaseUUID(synced).map { [$0] } ?? []
        case "conflict": path = LowercaseUUID(conflicted).map { [$0] } ?? []
        default: break
        }
        self.notes = notes
        self.lab = lab
        GallerySnapshot.takeSoon()
    }

    /// The sync line ("Retry blocked changes"), one state each.
    static let lineStates: Set<String> = ["line-blocked", "line-retrying", "line-reconnect", "line-offline", "line-pending", "line-behind"]

    private func buildLine(_ lab: SyncLab) async {
        for (title, html) in [("Fake grocery list", "<p>Fake lentils, fake rice, fake lemons.</p>"), ("Fake trip plan", "<p>Fake first day by the sea.</p>")] {
            _ = try? lab.server.otherDeviceSaves(UUID().uuidString.lowercased(), title: title, html: html, keys: lab.keys)
        }
        if state == "line-behind" { lab.server.schemaVersion = 0 }
        guard lab.unlock(), let session = lab.session else { return }
        await session.settle()
        let notes = SyncedNotes(session: session, keyHolder: lab.holder)
        let write = { (title: String, words: String) in
            guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else { return }
            SyncLab.type(words, in: controller)
            model.titleView.text = title
            model.commitComposition()
            model.flush(.debounce)
            notes.closed(id)
        }
        switch state {
        case "line-blocked", "line-retrying", "line-reconnect":
            lab.server.refusesWrites = true
            write("Fake refused note", "Fake words the server refused.")
            _ = notes.actions.createTag(named: "Fake refused tag")
            await session.settle()
            if state == "line-reconnect" { lab.reachability.report(false) }
            if state == "line-retrying" {
                lab.server.refusesWrites = false
                _ = lab.server.hold(.write)
                Task { await notes.status.retry() }
            }
        case "line-offline":
            lab.reachability.report(false)
        case "line-pending":
            // The server cannot be reached, but the network watch says online: the note
            // waits in its retry delay. The line shows it after 30 seconds.
            lab.server.isOffline = true
            write("Fake waiting note", "Fake words waiting to send.")
            await session.settle()
        case "line-behind":
            // Blocked before the server fell behind, as a past drain left it.
            try? await session.store.queue.write { db in
                try LocalNoteDatabase.insertQueueEntry(
                    db, operation: "create", entityType: "tag", entityId: UUID().uuidString.lowercased(),
                    payload: "{\"name\":\"Fake\",\"color\":\"stone\"}", at: LocalNoteDatabase.milliseconds(Date())
                )
                try db.execute(sql: "UPDATE syncQueue SET status = 'blocked', retryCount = 5, lastError = '[42501] Fake refusal', blockedAt = ?", arguments: [LocalNoteDatabase.milliseconds(Date())])
            }
            notes.status.refresh()
        default:
            break
        }
        notes.actions.dismissNotice()
        list = await lab.library()
        search = LibrarySearch.gallery(notes: list, query: "")
        self.notes = notes
        self.lab = lab
    }

    /// Pull to refresh in each library state.
    static let pullStates: Set<String> = ["pull-library", "pull-short", "pull-empty", "pull-failed", "pull-search", "pull-filter-empty", "pull-faded"]

    private func buildPull(_ lab: SyncLab) async {
        let titles = state == "pull-library" ? (1...14).map { "Fake note \($0)" } : state == "pull-empty" ? [] : ["Fake grocery list", "Fake trip plan"]
        for title in titles {
            _ = try? lab.server.otherDeviceSaves(UUID().uuidString.lowercased(), title: title, html: "<p>Fake words for \(title).</p>", keys: lab.keys)
        }
        guard lab.unlock(), let session = lab.session else { return }
        await session.settle()
        let notes = SyncedNotes(session: session, keyHolder: lab.holder)
        if state == "pull-faded" || state == "pull-filter-empty" {
            await buildTags(lab, session, notes)
        }
        list = await lab.library()
        search = LibrarySearch.gallery(notes: list, query: state == "pull-search" ? "zebra" : "")
        if state == "pull-filter-empty" {
            let library = Library()
            library.finishLoad(library.beginLoad(), with: .success(list))
            if let tag = notes.actions.tags.first(where: { $0.name == "Fake work" }) { library.toggleTagFilter(tag.id) }
            self.library = library
        }
        notes.actions.dismissNotice()
        // From here on each notes read waits, so the spinner can be seen.
        lab.server.pullDelay = .seconds(3)
        galleryLog("SYNC-GALLERY ready \(state) notes=\(list.count) full=\(session.fullSyncRuns)")
        self.notes = notes
        self.lab = lab
        if AutoPull.isRequested { Task { await AutoPull.run() } }
    }

    /// One pull to refresh: a real sync, joined if one runs, then the list again.
    private func pull(_ session: NoteSyncSession) async {
        galleryLog("SYNC-GALLERY pull began")
        await session.syncAndWait()
        if let lab { list = await lab.library() }
        galleryLog("SYNC-GALLERY pull ended full=\(session.fullSyncRuns)")
    }

    static let tagStates: Set<String> = ["tags", "filter", "filter-empty", "tag-editor", "tag-picker", "faded", "faded-delete"]

    private var sheet: String? {
        ["tag-editor", "tag-picker", "faded", "faded-delete", "kept-sheet", "pull-faded"].contains(state) ? state : nil
    }

    @ViewBuilder private func gallerySheet(_ actions: NoteActions) -> some View {
        switch state {
        case "tag-editor":
            if let tag = actions.tags.first { TagEditorSheet(actions: actions, mode: .edit(tag)) }
        case "tag-picker":
            if let id = list.first(where: { $0.pinned })?.id { TagPickerSheet(actions: actions, noteId: id) }
        case "kept-sheet":
            if let offers = notes?.keptDrafts { KeptDraftsSheet(offers: offers) { _ in } }
        default:
            FadedNotesScreen(actions: actions, now: Date(), asksToDeleteFirst: state == "faded-delete")
        }
    }

    /// Three tags, two of them on notes; one note pinned and one in the trash.
    private func buildTags(_ lab: SyncLab, _ session: NoteSyncSession, _ notes: SyncedNotes) async {
        let actions = notes.actions
        let make = { (title: String, html: String) -> LowercaseUUID? in
            let id = UUID().uuidString.lowercased()
            _ = try? lab.server.otherDeviceSaves(id, title: title, html: html, keys: lab.keys)
            return LowercaseUUID(id)
        }
        let journal = make("Fake morning pages", "<p>Fake slow coffee and a long walk.</p>")
        let reading = make("Fake reading list", "<p>Fake novels for the winter.</p>")
        let trashed = make("Fake old draft", "<p>Fake words no longer needed.</p>")
        await session.syncAndWait()
        guard case .success(let tagA) = actions.createTag(named: "Fake journal"),
              case .success(let tagB) = actions.createTag(named: "Fake reading"),
              case .success = actions.createTag(named: "Fake work") else { return }
        if let journal {
            actions.toggleTag(tagA.id, onNote: journal)
            actions.toggleTag(tagB.id, onNote: journal)
            actions.setPinned(noteId: journal, pinned: true)
        }
        if let reading { actions.toggleTag(tagB.id, onNote: reading) }
        if let trashed { actions.moveToTrash(noteId: trashed) }
        actions.dismissNotice()
        await session.settle()
    }

    private func newNote(_ notes: SyncedNotes) throws -> (LowercaseUUID, NoteScreenModel, NoteEditorController)? {
        guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else { return nil }
        return (id, model, controller)
    }
}
#endif
