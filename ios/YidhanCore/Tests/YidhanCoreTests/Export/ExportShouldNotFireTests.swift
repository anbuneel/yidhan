import Foundation
import Testing
@testable import YidhanCore

/// Where the export must not fire: locked notes, another user's notes, the trash, a lock
/// mid-export, and any file on disk.
@Suite("Export: where it should not fire") struct ExportShouldNotFireTests {
    // MARK: Locked notes

    @Test func lockedNotesAreLeftOutAndCounted() throws {
        let export = try ExportKit.export([
            ExportKit.note(1, title: "Opens", content: "<p>yes</p>"),
            ExportKit.locked(2),
            ExportKit.note(3, title: "Opens too", content: "<p>yes</p>"),
            ExportKit.locked(4),
        ])
        #expect(export.lockedCount == 2)
        #expect(export.noteCount == 2)
        let notes = try ExportKit.notes(export.files[0])
        #expect(notes.map { $0["title"] as? String } == ["Opens", "Opens too"])
        #expect(!notes.contains { ($0["title"] as? String)?.isEmpty == true })
        #expect(ExportCopy.lines(export).contains("2 notes could not be included — they could not be opened on this device."))
    }

    @Test func onlyLockedNotesExportNothingAndSaySo() throws {
        let export = try ExportKit.export([ExportKit.locked(1), ExportKit.locked(2), ExportKit.locked(3)])
        #expect(export.isEmpty)
        #expect(export.lockedCount == 3)
        #expect(ExportCopy.lines(export) == [
            "There are no notes to export.",
            "3 notes could not be included — they could not be opened on this device.",
        ])
    }

    @Test func anEmptyLibraryExportsNothing() throws {
        let export = try ExportKit.export([])
        #expect(export.isEmpty)
        #expect(ExportCopy.lines(export) == ["There are no notes to export."])
    }

    @Test func oneLockedNoteUsesTheWebsSingularSentence() {
        #expect(ExportCopy.omitted(1) == "1 note could not be included — it could not be opened on this device.")
        #expect(ExportCopy.omitted(0) == "")
    }

    @Test func theSummarySaysTheFilesAreNotEncrypted() throws {
        let export = try ExportKit.export([ExportKit.note(1, title: "a")])
        #expect(ExportCopy.lines(export).last == "Exported files are not encrypted.")
    }

    // MARK: What a file may hold

    /// Built from encrypted rows, as the library is: the file holds the words, and no id,
    /// user id, ciphertext, IV, hash or tag id. Another user's row and a trashed row are
    /// not in it.
    @Test func aFileHoldsOnlyTheFormatsFields() throws {
        let account = Fixtures.web.vault.account("migrated")
        let keys = account.masterKey
        let userId = uuid(account.userId)
        let otherUser = "c0000000-0000-4000-8000-000000000009"
        let mine = LibraryRows.encrypted(id: LibraryRows.ids[0], title: "Mine", content: "<p>Mine</p>", keys: keys, userId: userId)
        let theirs = LibraryRows.encrypted(id: LibraryRows.ids[1], title: "Theirs", content: "<p>Theirs</p>", keys: keys, userId: userId, storedUserId: otherUser)
        let trashed = LibraryRows.encrypted(id: LibraryRows.ids[2], title: "Trashed", content: "<p>Trashed</p>", keys: keys, userId: userId, deletedAt: "2026-12-10T09:00:00+00:00")
        let rows = PulledRows(
            notes: [mine, theirs, trashed],
            tags: [ServerTagRow(id: "d0000000-0000-4000-8000-000000000001", name: "kept", color: "sage")],
            noteTags: [
                ServerNoteTagRow(noteId: LibraryRows.ids[0], tagId: "d0000000-0000-4000-8000-000000000001"),
            ]
        )
        let library = try LibraryBuilder.build(rows, keys: keys, userId: userId)
        let export = try ExportKit.export(library)

        #expect(export.lockedCount == 1) // another user's row is shown locked
        #expect(export.noteCount == 1)
        let file = try #require(export.files.first)
        let text = ExportKit.text(file)
        for forbidden in [userId.value, otherUser, LibraryRows.ids[0], LibraryRows.ids[1], LibraryRows.ids[2],
                          "d0000000-0000-4000-8000-000000000001", mine.encryptedPayload!, mine.encryptionIv!, mine.contentHash!,
                          theirs.encryptedPayload!, trashed.encryptedPayload!, "Theirs", "Trashed"] {
            #expect(!text.contains(forbidden), "\(forbidden)")
        }
        #expect(!text.contains(Base64.encode(Data(keys.bytes))))

        let object = try ExportKit.object(file)
        #expect(Set(object.keys) == ["version", "exportedAt", "notes", "tags"])
        let notes = try ExportKit.notes(file)
        #expect(notes.allSatisfy { Set($0.keys) == ["title", "content", "tags", "pinned", "createdAt", "updatedAt"] })
        #expect(notes.first?["title"] as? String == "Mine")
        #expect(notes.first?["tags"] as? [String] == ["kept"])
        let tags = try #require(object["tags"] as? [[String: Any]])
        #expect(tags.allSatisfy { Set($0.keys) == ["name", "color"] })
    }

    // MARK: Lock during an export

    @Test @MainActor func lockingDuringAnExportStopsItAndKeepsNothing() async throws {
        let harness = try await unlockedHarness()
        let probe = BuildProbe()
        let controller = ExportController(library: harness.session.library, now: { ExportKit.exportedAt }, build: probe.build)

        controller.prepare()
        #expect(controller.state == .preparing)
        await probe.untilStarted()
        harness.session.lock()
        await controller.waitForRun()

        #expect(probe.sawCancellation)
        #expect(controller.state == .idle)
        #expect(controller.files.isEmpty)
    }

    @Test @MainActor func autoLockDuringAnExportStopsIt() async throws {
        let harness = try await unlockedHarness()
        let probe = BuildProbe()
        let controller = ExportController(library: harness.session.library, now: { ExportKit.exportedAt }, build: probe.build)

        controller.prepare()
        await probe.untilStarted()
        harness.session.didEnterBackground()
        harness.clock.advance(by: AppSession.defaultAutoLockAfter)
        harness.session.didBecomeActive()
        await controller.waitForRun()

        #expect(harness.session.screen == .locked)
        #expect(probe.sawCancellation)
        #expect(controller.state == .idle)
    }

    @Test @MainActor func signingOutDuringAnExportStopsIt() async throws {
        let harness = try await unlockedHarness()
        let probe = BuildProbe()
        let controller = ExportController(library: harness.session.library, now: { ExportKit.exportedAt }, build: probe.build)

        controller.prepare()
        await probe.untilStarted()
        await harness.session.signOut()
        await controller.waitForRun()

        #expect(probe.sawCancellation)
        #expect(controller.state == .idle)
    }

    /// A finished export waiting for the share sheet is dropped on lock.
    @Test @MainActor func lockingAfterAnExportDropsItsFiles() async throws {
        let harness = try await unlockedHarness()
        let controller = ExportController(library: harness.session.library, now: { ExportKit.exportedAt })
        controller.prepare()
        await controller.waitForRun()
        #expect(controller.files.count == 1)

        harness.session.lock()
        try await until { controller.state == .idle }
        #expect(controller.files.isEmpty)
    }

    /// The result of an export that finishes after a lock and a new unlock belongs to the
    /// old library, and is thrown away.
    @Test @MainActor func aResultFromBeforeALockIsNeverShown() async throws {
        let harness = try await unlockedHarness()
        let gate = BlockingBuild()
        let controller = ExportController(library: harness.session.library, now: { ExportKit.exportedAt }, build: gate.build)
        controller.prepare()
        await gate.untilStarted()
        harness.session.lock()
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        await harness.session.loadLibrary()
        gate.release()
        await controller.waitForRun()
        #expect(controller.state == .idle)
    }

    @Test @MainActor func prepareDoesNothingUnlessTheLibraryIsLoaded() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        let controller = ExportController(library: harness.session.library)
        controller.prepare()
        #expect(controller.state == .idle)
    }

    @Test @MainActor func onlyLockedNotesReachReadyWithNoFiles() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let keys = harness.keys("migrated")
        let userId = harness.userId("migrated")
        harness.puller.rows(PulledRows(notes: [LibraryRows.corrupted(id: LibraryRows.ids[0], keys: keys, userId: userId)]))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        let controller = ExportController(library: harness.session.library, now: { ExportKit.exportedAt })
        controller.prepare()
        await controller.waitForRun()
        guard case .ready(let export) = controller.state else {
            Issue.record("not ready: \(controller.state)")
            return
        }
        #expect(export.isEmpty)
        #expect(export.lockedCount == 1)
        #expect(controller.files.isEmpty)
    }

    // MARK: Nothing on disk

    /// The export and settings code has no way to write a file, a temporary file, or the
    /// pasteboard. The files reach the share sheet as data.
    @Test func noExportOrSettingsCodeWritesAFile() throws {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // …/Tests/YidhanCoreTests/Export
            .deletingLastPathComponent() // …/Tests/YidhanCoreTests
            .deletingLastPathComponent() // …/Tests
            .deletingLastPathComponent() // …/YidhanCore
            .deletingLastPathComponent() // ios
        let folders = [
            iosRoot.appendingPathComponent("YidhanCore/Sources/YidhanCore/Export"),
            iosRoot.appendingPathComponent("YidhanCore/Sources/YidhanCore/Settings"),
            iosRoot.appendingPathComponent("Yidhan/Settings"),
        ]
        let forbidden = ["FileManager", ".write(to", "createFile", "temporaryDirectory", "NSTemporaryDirectory",
                         "FileHandle", "UIPasteboard", "@SceneStorage", "@AppStorage", "fileURL", "NSLog", "print("]
        var checked = 0
        for folder in folders {
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
            #expect(!files.isEmpty, "\(folder.path) has no Swift files")
            for file in files {
                let source = try String(contentsOf: file, encoding: .utf8)
                for word in forbidden {
                    #expect(!source.contains(word), "\(file.lastPathComponent) uses \(word)")
                }
                checked += 1
            }
        }
        #expect(checked >= 4)
    }

    // MARK: Helpers

    @MainActor private func unlockedHarness() async throws -> SessionHarness {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        try #require(harness.session.library.notes.count == 2)
        return harness
    }
}

/// Waits, up to a second, for a condition the main actor will reach soon.
@MainActor func until(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<1000 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("condition not reached")
}

/// A build that runs until it is cancelled, and records that it saw it.
final class BuildProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var cancelled = false

    var sawCancellation: Bool { lock.withLock { cancelled } }

    var build: ExportController.Build {
        { [self] _, _, isCancelled in
            lock.withLock { started = true }
            // A hang guard, not the property: the property is that cancellation arrives,
            // and a build that never sees it still fails the test. The cancellation reaches
            // here through main-actor hops (lock, the library's observation, `stop`), which
            // wait behind every other test in a parallel run. On CI 5 seconds was not
            // enough under that load; 60 is, and still ends a real hang.
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                if isCancelled() {
                    lock.withLock { cancelled = true }
                    throw CancellationError()
                }
                usleep(500)
            }
            Issue.record("the build was never cancelled")
            throw CancellationError()
        }
    }

    func untilStarted() async {
        while !lock.withLock({ started }) { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

/// A build that holds until released, ignoring cancellation, then returns a real export.
final class BlockingBuild: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var released = false

    func release() { lock.withLock { released = true } }

    var build: ExportController.Build {
        { [self] notes, exportedAt, _ in
            lock.withLock { started = true }
            while !lock.withLock({ released }) { usleep(500) }
            return try LibraryExporter.export(notes, exportedAt: exportedAt, isCancelled: { false })
        }
    }

    func untilStarted() async {
        while !lock.withLock({ started }) { try? await Task.sleep(for: .milliseconds(1)) }
    }
}
