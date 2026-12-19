import Foundation
import Testing
@testable import YidhanCore

// 173-1: the backup the phone writes. Every note, tag and passphrase here is made up.

enum BackupKit {
    static let passphrase = "Fake backup passphrase 42"

    /// Seals as the real code does, with no Argon2id: the envelope at its real size, so
    /// split sizes are exact. Only for tests that never open the file.
    static func sizeOnlySeal(_ payload: Data, _ passphrase: String) throws -> Data {
        Data(EncryptedBackup.envelopeText(
            createdAt: WebTimestamp.string(ExportKit.exportedAt),
            saltText: Base64.encode(Data(count: EncryptedBackup.saltByteCount)),
            kdf: EncryptedBackup.writeParameters,
            ivText: Base64.encode(Data(count: AESGCM.ivByteCount)),
            ciphertextText: Base64.encode(Data(count: payload.count + AESGCM.tagByteCount))
        ).utf8)
    }

    static func write(_ notes: [LibraryNote], limits: AccountBackupWriter.Limits = .web) throws -> LibraryExport {
        try AccountBackupWriter.write(notes, passphrase: passphrase, exportedAt: ExportKit.exportedAt, timeZone: ExportKit.utc, limits: limits, isCancelled: { false }, seal: sizeOnlySeal)
    }

    static func payloads(_ notes: [LibraryNote], limits: AccountBackupWriter.Limits = .web) throws -> AccountBackupWriter.Payloads {
        try AccountBackupWriter.payloads(notes, exportedAt: ExportKit.exportedAt, limits: limits, isCancelled: { false })
    }
}

@Suite("Account backup: the file the phone writes") struct AccountBackupTests {
    @Test func thePayloadIsTheWebsVersionTwoExportFieldForField() throws {
        let work = ExportKit.tag("d0000000-0000-4000-8000-000000000001", "work", color: "sage")
        let payloads = try BackupKit.payloads([
            ExportKit.note(1, title: "Made-up \"title\" / slash", content: "<p>One</p>", pinned: true, tags: [work]),
            ExportKit.note(2, title: "", content: ""),
        ])
        let payload = try #require(payloads.parts.first?.data)
        let text = String(decoding: payload, as: UTF8.self)
        #expect(text.hasPrefix("{\n  \"version\": 2,\n  \"exportedAt\": \"2026-12-13T09:30:00.000Z\",\n  \"profile\": {\n    \"displayName\": null,\n    \"email\": \"\"\n  },\n  \"notes\": [\n    {\n      \"title\": \"Made-up \\\"title\\\" / slash\","))
        #expect(text.hasSuffix("  \"tags\": [\n    {\n      \"name\": \"work\",\n      \"color\": \"sage\"\n    }\n  ],\n  \"shareLinks\": []\n}"))
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        #expect(Array(object.keys).sorted() == ["exportedAt", "notes", "profile", "shareLinks", "tags", "version"])
        // The notes are written exactly as the JSON export writes them.
        let export = try ExportKit.export([
            ExportKit.note(1, title: "Made-up \"title\" / slash", content: "<p>One</p>", pinned: true, tags: [work]),
            ExportKit.note(2, title: "", content: ""),
        ])
        let jsonNotes = try #require(ExportKit.text(export.files[0]).components(separatedBy: "\"notes\": ").last?.components(separatedBy: ",\n  \"tags\"").first)
        #expect(text.contains("\"notes\": " + jsonNotes + ",\n  \"tags\""))
    }

    @Test func theEnvelopeOverheadIsExact() throws {
        for size in [0, 1, 2, 3, 100, 1001] {
            let sealed = try BackupKit.sizeOnlySeal(Data(count: size), "")
            #expect(sealed.count == AccountBackupWriter.sealedFileByteCount(payloadBytes: size), "\(size)")
        }
        let limit = BackupRestore.maxFileByteCount
        let max = AccountBackupWriter.maxPayloadByteCount(forFileBytes: limit)
        #expect(AccountBackupWriter.sealedFileByteCount(payloadBytes: max) <= limit)
        #expect(AccountBackupWriter.sealedFileByteCount(payloadBytes: max + 3) > limit)
    }

    @Test func aLibraryOver1000NotesIsSplitAndEachPartIsInsideTheLimits() throws {
        let backup = try BackupKit.write(ExportKit.many(2001))
        #expect(backup.files.map(\.noteCount) == [1000, 1000, 1])
        #expect(backup.files.map(\.name) == [
            "yidhan-backup-2026-12-13-093000-part-1-of-3.yidhan",
            "yidhan-backup-2026-12-13-093000-part-2-of-3.yidhan",
            "yidhan-backup-2026-12-13-093000-part-3-of-3.yidhan",
        ])
        #expect(backup.noteCount == 2001)
        #expect(BackupCopy.lines(backup).contains(BackupCopy.split))
    }

    @Test func aLibraryOver10MBIsSplitSoEverySealedFileIsAtMost10MB() throws {
        // About 2.4 MB of words per note: four notes do not fit one 10 MB file.
        let words = String(repeating: "A made-up line of filler, nothing more. ", count: 60_000)
        let notes = (1...4).map { ExportKit.note($0, title: "Big \($0)", content: "<p>\(words)</p>") }
        let backup = try BackupKit.write(notes)
        #expect(backup.files.count == 2)
        for file in backup.files {
            #expect(file.data.count <= BackupRestore.maxFileByteCount, "\(file.name)")
            #expect(!file.isOverSizeLimit)
        }
        #expect(backup.files.map(\.noteCount).reduce(0, +) == 4)
    }

    @Test func aSmallLibraryIsOneFileWithTheWebsName() throws {
        let backup = try BackupKit.write(ExportKit.many(3))
        #expect(backup.files.map(\.name) == ["yidhan-backup-2026-12-13-093000.yidhan"])
        #expect(BackupCopy.lines(backup).first == "3 notes, in 1 file.")
        #expect(BackupCopy.lines(backup).last == BackupCopy.encryptedNote)
    }

    /// The phone's file, opened and read by the restore: the same notes come back.
    @Test func aPhoneBackupRestoresOnThePhone() throws {
        let work = ExportKit.tag("d0000000-0000-4000-8000-000000000001", "work", color: "sage")
        let notes = [
            ExportKit.note(1, title: "Made-up caf\u{E9} \u{1F511}", content: "<p>One <strong>two</strong></p>", pinned: true, tags: [work]),
            ExportKit.note(2, title: "Second", content: "<ul><li><p>a</p></li></ul>"),
        ]
        let backup = try AccountBackupWriter.write(notes, passphrase: BackupKit.passphrase, exportedAt: ExportKit.exportedAt, timeZone: ExportKit.utc, isCancelled: { false })
        let file = try #require(backup.files.first)
        let payload = try EncryptedBackup.open(fileData: file.data, passphrase: BackupKit.passphrase)
        let plan = try BackupRestorePlan.read(payload: payload, now: Date())
        #expect(plan.version == 2)
        #expect(plan.notes.map(\.title) == notes.map(\.title))
        #expect(plan.notes.map(\.content) == notes.map(\.content))
        #expect(plan.notes.map(\.pinned) == [true, false])
        #expect(plan.notes[0].tagKeys == ["work"])
        #expect(plan.tags == [BackupRestorePlan.Tag(key: "work", name: "work", color: "sage")])
        #expect(WebTimestamp.string(plan.notes[0].createdAt) == WebTimestamp.string(notes[0].createdAt!))
        #expect(WebTimestamp.string(plan.notes[0].updatedAt) == WebTimestamp.string(notes[0].updatedAt!))
    }
}

@Suite("Account backup: where it should not fire") struct AccountBackupShouldNotFireTests {
    @Test func lockedNotesAreLeftOutAndCounted() throws {
        let backup = try BackupKit.write([ExportKit.note(1, title: "Opens"), ExportKit.locked(2), ExportKit.locked(3)])
        #expect(backup.noteCount == 1)
        #expect(backup.lockedCount == 2)
        #expect(BackupCopy.lines(backup).contains(ExportCopy.omitted(2)))
        let payloads = try BackupKit.payloads([ExportKit.note(1, title: "Opens"), ExportKit.locked(2)])
        let object = try #require(try JSONSerialization.jsonObject(with: payloads.parts[0].data) as? [String: Any])
        #expect((object["notes"] as? [Any])?.count == 1)
    }

    @Test func onlyLockedNotesMakeNoFile() throws {
        let backup = try BackupKit.write([ExportKit.locked(1)])
        #expect(backup.isEmpty)
        #expect(BackupCopy.lines(backup) == [ExportCopy.nothingToExport, ExportCopy.omitted(1)])
    }

    @Test(arguments: [
        ("short pass", "Passphrase must be at least 12 characters"),
        ("alllowercaseletters", "Use a stronger passphrase. Mix words with spaces, numbers, or symbols."),
        ("", "Passphrase must be at least 12 characters"),
    ])
    func aWeakBackupPassphraseIsRefused(passphrase: String, message: String) {
        #expect(BackupCopy.passphraseProblem(passphrase, confirmation: passphrase) == message)
    }

    @Test func twoPassphrasesThatDoNotMatchAreRefused() {
        #expect(BackupCopy.passphraseProblem(BackupKit.passphrase, confirmation: BackupKit.passphrase + " ") == BackupCopy.mismatch)
        #expect(BackupCopy.passphraseProblem(BackupKit.passphrase, confirmation: BackupKit.passphrase) == nil)
    }

    @Test func aCancelledBackupReturnsNothing() {
        var calls = 0
        #expect(throws: CancellationError.self) {
            _ = try AccountBackupWriter.write(ExportKit.many(5), passphrase: BackupKit.passphrase, exportedAt: ExportKit.exportedAt, timeZone: ExportKit.utc, limits: .web, isCancelled: {
                calls += 1
                return calls > 2
            }, seal: BackupKit.sizeOnlySeal)
        }
    }

    // MARK: The controller

    @Test @MainActor func aWeakPassphraseStartsNothing() async throws {
        let harness = try await unlockedHarness()
        let probe = BackupProbe()
        let controller = BackupController(library: harness.session.library, now: { ExportKit.exportedAt }, build: probe.build)
        #expect(controller.start(passphrase: "weak", confirmation: "weak") == "Passphrase must be at least 12 characters")
        #expect(controller.state == .idle)
        #expect(!probe.didStart)
    }

    @Test @MainActor func lockingDuringABackupStopsItAndKeepsNothing() async throws {
        let harness = try await unlockedHarness()
        let probe = BackupProbe()
        let controller = BackupController(library: harness.session.library, now: { ExportKit.exportedAt }, build: probe.build)
        #expect(controller.start(passphrase: BackupKit.passphrase, confirmation: BackupKit.passphrase) == nil)
        #expect(controller.state == .preparing)
        await probe.untilStarted()
        harness.session.lock()
        await controller.waitForRun()
        #expect(probe.sawCancellation)
        #expect(controller.state == .idle)
        #expect(controller.files.isEmpty)
    }

    @Test @MainActor func signingOutDuringABackupStopsIt() async throws {
        let harness = try await unlockedHarness()
        let probe = BackupProbe()
        let controller = BackupController(library: harness.session.library, now: { ExportKit.exportedAt }, build: probe.build)
        controller.start(passphrase: BackupKit.passphrase, confirmation: BackupKit.passphrase)
        await probe.untilStarted()
        await harness.session.signOut()
        await controller.waitForRun()
        #expect(probe.sawCancellation)
        #expect(controller.state == .idle)
    }

    /// A finished backup waiting for the share sheet is dropped on lock.
    @Test @MainActor func lockingAfterABackupDropsItsFiles() async throws {
        let harness = try await unlockedHarness()
        let controller = BackupController(library: harness.session.library, now: { ExportKit.exportedAt }) { notes, passphrase, exportedAt, isCancelled in
            try AccountBackupWriter.write(notes, passphrase: passphrase, exportedAt: exportedAt, timeZone: ExportKit.utc, limits: .web, isCancelled: isCancelled, seal: BackupKit.sizeOnlySeal)
        }
        controller.start(passphrase: BackupKit.passphrase, confirmation: BackupKit.passphrase)
        await controller.waitForRun()
        #expect(controller.files.count == 1)
        harness.session.lock()
        try await until { controller.state == .idle }
        #expect(controller.files.isEmpty)
    }

    /// The files the share sheet gets are sealed: none holds a title, a body or a tag.
    @Test @MainActor func theSharedBytesHoldNoPlaintext() async throws {
        let harness = try await unlockedHarness()
        let controller = BackupController(library: harness.session.library, now: { ExportKit.exportedAt })
        controller.start(passphrase: BackupKit.passphrase, confirmation: BackupKit.passphrase)
        await controller.waitForRun()
        let file = try #require(controller.files.first)
        let text = String(decoding: file.data, as: UTF8.self)
        for note in harness.session.library.notes {
            if !note.title.isEmpty { #expect(!text.contains(note.title)) }
            #expect(!text.contains(note.content))
        }
        #expect(!text.contains(BackupKit.passphrase))
        #expect(file.name.hasSuffix(".yidhan"))
    }

    @MainActor private func unlockedHarness() async throws -> SessionHarness {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        try #require(harness.session.library.notes.count == 2)
        return harness
    }
}

/// A backup build that runs until it is cancelled, and records that it saw it.
final class BackupProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var cancelled = false

    var sawCancellation: Bool { lock.withLock { cancelled } }
    var didStart: Bool { lock.withLock { started } }

    var build: BackupController.Build {
        { [self] _, _, _, isCancelled in
            lock.withLock { started = true }
            // A hang guard, as in `BuildProbe`: generous for a loaded CI machine.
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                if isCancelled() {
                    lock.withLock { cancelled = true }
                    throw CancellationError()
                }
                usleep(500)
            }
            Issue.record("the backup was never cancelled")
            throw CancellationError()
        }
    }

    func untilStarted() async {
        while !lock.withLock({ started }) { try? await Task.sleep(for: .milliseconds(1)) }
    }
}
