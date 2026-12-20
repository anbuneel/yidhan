import Foundation
import Testing
@testable import YidhanCore

/// The Markdown and account exports (173-2): what they write, and where they must not
/// fire. Every note, tag, email and token here is made up.
@Suite("Markdown and account exports") struct MarkdownAccountExportTests {
    static let utc = ExportKit.utc

    static func markdown(_ notes: [LibraryNote], maxBytes: Int = MarkdownExporter.maxBytes) throws -> LibraryExport {
        try MarkdownExporter.export(notes, exportedAt: ExportKit.exportedAt, timeZone: utc, maxBytes: maxBytes, isCancelled: { false })
    }

    static let account = AccountExportDetails(
        profile: AccountProfile(displayName: "Made-up Name", email: "made-up@example.invalid"),
        tags: [ExportKit.tag("t-1", "work"), ExportKit.tag("t-2", "unused", color: "plum")],
        shareLinks: [AccountShareLink(noteId: ExportKit.id(1).value, token: "ZmFrZS10b2tlbg", expiresAt: nil, createdAt: "2026-12-01T00:00:00+00:00")]
    )

    static func accountFile(_ notes: [LibraryNote], account: AccountExportDetails = account) throws -> LibraryExport {
        try AccountExportWriter.write(notes, account: account, exportedAt: ExportKit.exportedAt, timeZone: utc, isCancelled: { false })
    }

    // MARK: Converter edge cases

    /// The rules the web's regular expressions give, written out, so a reader of this
    /// test sees what each kind of note becomes. `web-markdown-export.json` checks the
    /// same and more against the web itself.
    @Test(arguments: [
        ("<p>One</p><p>Two</p>", "One\n\nTwo"),
        ("<p>Line one<br>Line two</p>", "Line one\nLine two"),
        ("<h1>One</h1><h3>Three</h3>", "# One\n\n### Three"),
        ("<p><strong><em>both</em></strong></p>", "***both***"),
        ("<pre><code>a &lt; b</code></pre>", "```\na < b\n```"),
        ("<p>A</p><hr><p>B</p>", "A\n\n---\n\nB"),
        ("", ""),
        // Kept as HTML: Markdown would not import back the same.
        ("<ul><li><p>One</p><ul><li><p>Nested</p></li></ul></li></ul>", "<ul><li><p>One</p><ul><li><p>Nested</p></li></ul></li></ul>"),
        ("<p><a href=\"https://example.invalid\" target=\"_blank\" rel=\"noopener noreferrer\"><strong><em><s><u>all</u></s></em></strong></a></p>",
         "<p><a href=\"https://example.invalid\" target=\"_blank\" rel=\"noopener noreferrer\"><strong><em><s><u>all</u></s></em></strong></a></p>"),
        ("<p>*not emphasis*</p>", "<p>*not emphasis*</p>"),
        // Decoded, and escaped again by the importer: the text comes back the same.
        ("<p>&amp; &lt;b&gt;</p>", "& <b>"),
        ("<p></p>", "<p></p>"),
    ])
    func converts(_ html: String, _ expected: String) throws {
        #expect(try WebMarkdown.htmlToMarkdown(html) == expected)
    }

    @Test func composedAndDecomposedTextStayAsStored() throws {
        let composed = try WebMarkdown.htmlToMarkdown("<p>caf\u{E9}</p>")
        let decomposed = try WebMarkdown.htmlToMarkdown("<p>cafe\u{301}</p>")
        #expect(Array(composed.utf16) == Array("caf\u{E9}".utf16))
        #expect(Array(decomposed.utf16) == Array("cafe\u{301}".utf16))
    }

    // MARK: Markdown export

    @Test func lockedNotesAreLeftOutAndCounted() throws {
        let export = try Self.markdown([
            ExportKit.note(1, title: "Opens", content: "<p>yes</p>"),
            ExportKit.locked(2),
            ExportKit.locked(3),
        ])
        #expect(export.noteCount == 1)
        #expect(export.lockedCount == 2)
        let text = ExportKit.text(try #require(export.files.first))
        #expect(text == "---\n# Opens\n---\n\nyes")
        #expect(ExportCopy.lines(export, format: .markdown).contains(ExportCopy.omitted(2)))
        #expect(ExportCopy.lines(export, format: .markdown).last == ExportCopy.notEncrypted)
    }

    @Test func onlyLockedNotesExportNothing() throws {
        let export = try Self.markdown([ExportKit.locked(1)])
        #expect(export.isEmpty)
        #expect(ExportCopy.lines(export, format: .markdown) == [ExportCopy.nothingToExport, ExportCopy.omitted(1)])
    }

    /// No title reaches a file name: path parts, slashes and control characters stay in
    /// the file's text.
    @Test func aTitleNeverReachesTheFileName() throws {
        let titles = ["../../etc/passwd", "a/b", "c\\d", "nul\u{0}byte", "line\nbreak", ".", "..", "\u{202E}gpj.exe"]
        let export = try Self.markdown(titles.enumerated().map { ExportKit.note($0.offset + 1, title: $0.element, content: "<p>x</p>") })
        let file = try #require(export.files.first)
        #expect(export.files.count == 1)
        #expect(file.name == "yidhan-export-2026-12-13-093000.md")
        #expect(ExportKit.text(file).contains("# ../../etc/passwd\n"))
    }

    @Test func aLibraryOverTheLimitIsSplitAndEachPartIsAWholeFile() throws {
        let notes = (1...5).map { ExportKit.note($0, title: "N\($0)", content: "<p>Body \($0)</p>") }
        let one = try Self.markdown(notes, maxBytes: .max)
        let whole = try #require(one.files.first).data.count
        // Exactly the limit: one file.
        #expect(try Self.markdown(notes, maxBytes: whole).files.count == 1)
        // One byte less: two files, each within it, each starting as the importer expects.
        let split = try Self.markdown(notes, maxBytes: whole - 1)
        #expect(split.files.count == 2)
        #expect(split.files.allSatisfy { $0.data.count <= whole - 1 })
        #expect(split.files.allSatisfy { ExportKit.text($0).hasPrefix("---\n# ") })
        #expect(split.files.map(\.name) == ["yidhan-export-2026-12-13-093000-part-1-of-2.md", "yidhan-export-2026-12-13-093000-part-2-of-2.md"])
        #expect(split.files.map(\.noteCount).reduce(0, +) == 5)
        // Joined back, the parts are the single file.
        #expect(split.files.map(ExportKit.text).joined(separator: MarkdownExporter.separator) == ExportKit.text(try #require(one.files.first)))
    }

    @Test func aNoteTooLargeForAnyFileIsAloneAndCounted() throws {
        let export = try Self.markdown([
            ExportKit.note(1, title: "Small", content: "<p>s</p>"),
            ExportKit.note(2, title: "Large", content: "<p>" + String(repeating: "l", count: 400) + "</p>"),
            ExportKit.note(3, title: "Small too", content: "<p>t</p>"),
        ], maxBytes: 200)
        #expect(export.oversizedCount == 1)
        #expect(export.files.map(\.noteCount) == [1, 1, 1])
        #expect(export.files.map(\.isOverSizeLimit) == [false, true, false])
    }

    @Test func anExportStopsWhenCancelled() {
        var checks = 0
        #expect(throws: CancellationError.self) {
            try MarkdownExporter.export((1...5).map { ExportKit.note($0, content: "<p>x</p>") }, exportedAt: ExportKit.exportedAt, isCancelled: {
                checks += 1
                return checks > 2
            })
        }
        #expect(throws: CancellationError.self) {
            try AccountExportWriter.write([ExportKit.note(1, content: "<p>x</p>")], account: Self.account, exportedAt: ExportKit.exportedAt, isCancelled: { true })
        }
    }

    // MARK: Account export

    @Test func theAccountFileHasTheWebsFieldsInOrder() throws {
        let export = try Self.accountFile([
            ExportKit.note(1, title: "", content: "<p>Untitled one</p>", tags: [ExportKit.tag("t-1", "work")]),
            ExportKit.locked(2),
            ExportKit.note(3, title: "Local tag", content: "<p>x</p>", tags: [ExportKit.tag("t-3", "phone-only", color: nil)]),
        ])
        #expect(export.lockedCount == 1)
        let file = try #require(export.files.first)
        #expect(file.name == "yidhan-full-backup-2026-12-13-093000.json")
        let text = ExportKit.text(file)
        #expect(text.hasPrefix("{\n  \"version\": 2,\n  \"exportedAt\": \"2026-12-13T09:30:00.000Z\",\n  \"profile\": {\n    \"displayName\": \"Made-up Name\",\n    \"email\": \"made-up@example.invalid\"\n  },\n  \"notes\": ["))
        let object = try ExportKit.object(file)
        // Every account tag, the one on no note included, and the one only on the phone.
        let tags = try #require(object["tags"] as? [[String: String]])
        #expect(tags.map { $0["name"] } == ["phone-only", "unused", "work"])
        #expect(tags.first?["color"] == "stone")
        let links = try #require(object["shareLinks"] as? [[String: Any]])
        #expect(links.count == 1)
        #expect(links.first?["noteTitle"] as? String == "Untitled")
        #expect(links.first?["expiresAt"] is NSNull)
        // No id of a note, a tag or the user, no ciphertext and no key.
        for forbidden in ["t-1", "t-3", ExportKit.id(3).value, "encrypted", "iv"] {
            #expect(!text.contains("\"\(forbidden)\""), "\(forbidden)")
        }
    }

    @Test func aBackupStillWritesAnEmptyProfileAndNoShareLinks() throws {
        let payloads = try AccountBackupWriter.payloads([ExportKit.note(1, title: "a", content: "<p>b</p>")], exportedAt: ExportKit.exportedAt, limits: .web, isCancelled: { false })
        let text = String(decoding: try #require(payloads.parts.first).data, as: UTF8.self)
        #expect(text.contains("\"profile\": {\n    \"displayName\": null,\n    \"email\": \"\"\n  },"))
        #expect(text.hasSuffix("\"shareLinks\": []\n}"))
    }

    /// The web writes the full backup for an account with no notes: its profile, tags
    /// and share links, and an empty note list (`exportFullAccountData`).
    @Test func anAccountWithNoNotesStillGetsItsFullBackup() throws {
        let export = try Self.accountFile([])
        #expect(export.noteCount == 0)
        #expect(export.lockedCount == 0)
        let file = try #require(export.files.first)
        #expect(export.files.count == 1)
        #expect(file.name == "yidhan-full-backup-2026-12-13-093000.json")
        #expect(file.noteCount == 0)
        let text = ExportKit.text(file)
        #expect(text.contains("\n  \"notes\": [],\n  \"tags\": [\n"))
        let object = try ExportKit.object(file)
        #expect(object["version"] as? Int == 2)
        #expect((object["notes"] as? [Any])?.isEmpty == true)
        #expect((object["tags"] as? [[String: String]])?.map { $0["name"] } == ["unused", "work"])
        #expect((object["shareLinks"] as? [[String: Any]])?.first?["noteTitle"] as? String == "Untitled")
        #expect(AccountExportCopy.lines(export, letters: 1) == [AccountExportCopy.noNotes, "It lists 1 letter.", ExportCopy.notEncrypted])
    }

    /// Every note locked: the web leaves them all out and still writes the file. A share
    /// link to a locked note is "Untitled", as the web's lookup of its empty title gives.
    @Test func anAccountWithOnlyLockedNotesGetsItsFullBackupAndTheCount() throws {
        let locked = AccountExportDetails(
            profile: Self.account.profile, tags: [],
            shareLinks: [AccountShareLink(noteId: ExportKit.id(2).value, token: "ZmFrZS10b2tlbg", expiresAt: nil, createdAt: "2026-12-01T00:00:00+00:00")]
        )
        let export = try Self.accountFile([ExportKit.locked(1), ExportKit.locked(2)], account: locked)
        #expect(export.noteCount == 0)
        #expect(export.lockedCount == 2)
        let file = try #require(export.files.first)
        #expect(export.files.count == 1)
        let object = try ExportKit.object(file)
        #expect((object["notes"] as? [Any])?.isEmpty == true)
        #expect((object["tags"] as? [Any])?.isEmpty == true)
        #expect((object["shareLinks"] as? [[String: Any]])?.first?["noteTitle"] as? String == "Untitled")
        #expect(AccountExportCopy.lines(export, letters: 1) == [AccountExportCopy.noNotes, "It lists 1 letter.", ExportCopy.omitted(2), ExportCopy.notEncrypted])
    }

    /// Where the change must not reach: the sealed backup and the plain exports still
    /// write nothing for a library with no note to export.
    @Test func theOtherExportsOfAnEmptyLibraryStillWriteNothing() throws {
        for notes in [[LibraryNote](), [ExportKit.locked(1)]] {
            let payloads = try AccountBackupWriter.payloads(notes, exportedAt: ExportKit.exportedAt, limits: .web, isCancelled: { false })
            #expect(payloads.parts.isEmpty)
            #expect(try Self.markdown(notes).isEmpty)
            #expect(try LibraryExporter.export(notes, exportedAt: ExportKit.exportedAt, timeZone: Self.utc, isCancelled: { false }).isEmpty)
        }
    }

    @Test func theAccountSummarySaysTheFileIsNotEncrypted() throws {
        let export = try Self.accountFile([ExportKit.note(1, title: "a", content: "<p>b</p>"), ExportKit.locked(2)])
        let lines = AccountExportCopy.lines(export, letters: 1)
        #expect(lines == ["1 note, in 1 file.", "It lists 1 letter.", ExportCopy.omitted(1), ExportCopy.notEncrypted])
    }
}

// MARK: - Controllers

/// The controllers, through a real session: a lock, auto-lock or sign-out stops the
/// export and drops its files, and failures are said, never written as a file.
@Suite("Markdown and account exports: where they should not fire") struct MarkdownAccountShouldNotFireTests {
    @Test @MainActor func theMarkdownControllerWritesMarkdown() async throws {
        let harness = try await unlockedHarness()
        let controller = ExportController(library: harness.session.library, format: .markdown, now: { ExportKit.exportedAt }, timeZone: ExportKit.utc)
        controller.prepare()
        await controller.waitForRun()
        let files = controller.files
        #expect(files.count == 1)
        #expect(files.first?.name.hasSuffix(".md") == true)
        #expect(ExportKit.text(try #require(files.first)).hasPrefix("---\n# "))
    }

    /// The JSON export is untouched by the format option.
    @Test @MainActor func theJSONControllerStillWritesJSON() async throws {
        let harness = try await unlockedHarness()
        let controller = ExportController(library: harness.session.library, now: { ExportKit.exportedAt }, timeZone: ExportKit.utc)
        controller.prepare()
        await controller.waitForRun()
        #expect(controller.files.first?.name == "yidhan-backup-2026-12-13-093000.json")
        #expect(try ExportKit.object(try #require(controller.files.first))["version"] as? Int == 1)
    }

    @Test @MainActor func aFailedMarkdownExportIsSaidAndHoldsNothing() async throws {
        let harness = try await unlockedHarness()
        struct Broken: Error {}
        let controller = ExportController(library: harness.session.library, format: .markdown, now: { ExportKit.exportedAt }) { _, _, _ in throw Broken() }
        controller.prepare()
        await controller.waitForRun()
        #expect(controller.state == .failed("Could not save the Markdown export"))
        #expect(controller.files.isEmpty)
    }

    @Test @MainActor func lockingDuringAMarkdownExportStopsIt() async throws {
        let harness = try await unlockedHarness()
        let probe = BuildProbe()
        let controller = ExportController(library: harness.session.library, format: .markdown, now: { ExportKit.exportedAt }, build: probe.build)
        controller.prepare()
        await probe.untilStarted()
        harness.session.lock()
        await controller.waitForRun()
        #expect(probe.sawCancellation)
        #expect(controller.state == .idle)
        #expect(controller.files.isEmpty)
    }

    // MARK: Account

    @Test @MainActor func anAccountExportReadsThenWrites() async throws {
        let harness = try await unlockedHarness()
        let reads = ReadCounter()
        let controller = accountController(harness, read: { userId in
            reads.add(userId)
            return MarkdownAccountExportTests.account
        })
        controller.prepare()
        #expect(controller.state == .preparing)
        await controller.waitForRun()
        guard case .ready(let export, let letters) = controller.state else {
            Issue.record("not ready: \(controller.state)")
            return
        }
        #expect(letters == 1)
        #expect(export.noteCount == 2)
        #expect(reads.userIds == [harness.userId("migrated")])
        #expect(controller.files.first?.name == "yidhan-full-backup-2026-12-13-093000.json")
    }

    @Test @MainActor func anEmptyLibraryGetsItsFullBackup() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(PulledRows(notes: []))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        guard case .loaded(let notes, _) = harness.session.library.state else {
            Issue.record("not loaded")
            return
        }
        try #require(notes.isEmpty)
        let controller = accountController(harness, read: { _ in MarkdownAccountExportTests.account })
        controller.prepare()
        await controller.waitForRun()
        guard case .ready(let export, let letters) = controller.state else {
            Issue.record("not ready: \(controller.state)")
            return
        }
        #expect(export.noteCount == 0)
        #expect(letters == 1)
        #expect(controller.files.count == 1)
    }

    @Test @MainActor func anEmptyLibraryOfflineStillWritesNoFile() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(PulledRows(notes: []))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        let controller = accountController(harness, read: { _ in throw AccountExportFailure.offline })
        controller.prepare()
        await controller.waitForRun()
        #expect(controller.state == .failed(.offline))
        #expect(controller.files.isEmpty)
    }

    @Test @MainActor func offlineSaysSoAndWritesNoFile() async throws {
        let harness = try await unlockedHarness()
        let controller = accountController(harness, read: { _ in throw AccountExportFailure.offline })
        controller.prepare()
        await controller.waitForRun()
        #expect(controller.state == .failed(.offline))
        #expect(controller.files.isEmpty)
        #expect(AccountExportCopy.failure(.offline).contains("needs a connection"))
    }

    @Test @MainActor func aServerFailureSaysSoAndWritesNoFile() async throws {
        let harness = try await unlockedHarness()
        struct Odd: Error {}
        for failure: any Error in [AccountExportFailure.server, Odd()] {
            let controller = accountController(harness, read: { _ in throw failure })
            controller.prepare()
            await controller.waitForRun()
            #expect(controller.state == .failed(.server))
            #expect(controller.files.isEmpty)
        }
    }

    @Test @MainActor func anotherAccountsSessionEndsQuietly() async throws {
        let harness = try await unlockedHarness()
        let controller = accountController(harness, read: { _ in throw AccountExportFailure.accountChanged })
        controller.prepare()
        await controller.waitForRun()
        #expect(controller.state == .idle)
    }

    @Test @MainActor func lockingDuringTheServerReadStopsItAndKeepsNothing() async throws {
        let harness = try await unlockedHarness()
        let gate = ReadGate()
        let controller = accountController(harness, read: { _ in try await gate.wait() })
        controller.prepare()
        await gate.untilStarted()
        harness.session.lock()
        await controller.waitForRun()
        #expect(gate.sawCancellation)
        #expect(controller.state == .idle)
        #expect(controller.files.isEmpty)
    }

    @Test @MainActor func signingOutDuringTheServerReadStopsIt() async throws {
        let harness = try await unlockedHarness()
        let gate = ReadGate()
        let controller = accountController(harness, read: { _ in try await gate.wait() })
        controller.prepare()
        await gate.untilStarted()
        await harness.session.signOut()
        await controller.waitForRun()
        #expect(gate.sawCancellation)
        #expect(controller.state == .idle)
    }

    @Test @MainActor func lockingDuringTheBuildStopsIt() async throws {
        let harness = try await unlockedHarness()
        let probe = BuildProbe()
        let controller = AccountExportController(
            library: harness.session.library, userId: harness.userId("migrated"), now: { ExportKit.exportedAt },
            read: { _ in MarkdownAccountExportTests.account },
            build: { notes, _, exportedAt, isCancelled in try probe.build(notes, exportedAt, isCancelled) }
        )
        controller.prepare()
        await probe.untilStarted()
        harness.session.lock()
        await controller.waitForRun()
        #expect(probe.sawCancellation)
        #expect(controller.state == .idle)
    }

    @Test @MainActor func lockingAfterAnAccountExportDropsItsFiles() async throws {
        let harness = try await unlockedHarness()
        let controller = accountController(harness, read: { _ in MarkdownAccountExportTests.account })
        controller.prepare()
        await controller.waitForRun()
        #expect(controller.files.count == 1)
        harness.session.lock()
        try await until { controller.state == .idle }
        #expect(controller.files.isEmpty)
    }

    /// A read that ends after a lock and a new unlock belongs to the old library.
    @Test @MainActor func aResultFromBeforeALockIsNeverShown() async throws {
        let harness = try await unlockedHarness()
        let gate = ReadGate(ignoresCancellation: true)
        let controller = accountController(harness, read: { _ in try await gate.wait() })
        controller.prepare()
        await gate.untilStarted()
        harness.session.lock()
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        await harness.session.loadLibrary()
        gate.release()
        await controller.waitForRun()
        #expect(controller.state == .idle)
        #expect(controller.files.isEmpty)
    }

    /// A sync refresh is not a lock: a push or a change from another device that lands
    /// during the server read must not drop the backup without a word.
    @Test @MainActor func aRefreshDuringTheServerReadKeepsTheBackup() async throws {
        let harness = try await unlockedHarness()
        let gate = ReadGate()
        let reads = ReadCounter()
        let controller = accountController(harness, read: { userId in
            reads.add(userId)
            return try await gate.wait()
        })
        controller.prepare()
        await gate.untilStarted()
        refresh(harness.session.library)
        refresh(harness.session.library)
        gate.release()
        await controller.waitForRun()
        guard case .ready(let export, _) = controller.state else {
            Issue.record("not ready: \(controller.state)")
            return
        }
        #expect(export.noteCount == 2)
        // One server read: a refresh never starts the read again.
        #expect(reads.userIds.count == 1)
    }

    @Test @MainActor func aRefreshDuringAMarkdownExportKeepsIt() async throws {
        let harness = try await unlockedHarness()
        let build = BlockingBuild()
        let controller = ExportController(library: harness.session.library, format: .markdown, now: { ExportKit.exportedAt }, build: build.build)
        controller.prepare()
        await build.untilStarted()
        refresh(harness.session.library)
        build.release()
        await controller.waitForRun()
        #expect(controller.files.count == 1)
    }

    @Test @MainActor func prepareDoesNothingUnlessTheLibraryIsLoaded() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        let reads = ReadCounter()
        let controller = accountController(harness, read: { reads.add($0); return MarkdownAccountExportTests.account })
        controller.prepare()
        #expect(controller.state == .idle)
        #expect(reads.userIds.isEmpty)
    }

    // MARK: Helpers

    /// A sync refresh as the library sees it: a new generation, the same state. Done on
    /// the main actor with no detached work, so a test whose build holds a pool thread
    /// cannot starve it (`session.loadLibrary()` decrypts in a detached task, and on a
    /// CI runner's three pool threads that deadlocked against the held build).
    @MainActor private func refresh(_ library: Library) {
        guard case .loaded(let notes, _) = library.state else {
            Issue.record("not loaded")
            return
        }
        library.finishLoad(library.beginLoad(), with: .success(notes))
    }

    @MainActor private func accountController(_ harness: SessionHarness, read: @escaping AccountExportController.Read) -> AccountExportController {
        AccountExportController(library: harness.session.library, userId: harness.userId("migrated"), now: { ExportKit.exportedAt }, read: read) { notes, account, exportedAt, isCancelled in
            try AccountExportWriter.write(notes, account: account, exportedAt: exportedAt, timeZone: ExportKit.utc, isCancelled: isCancelled)
        }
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

final class ReadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [LowercaseUUID] = []
    func add(_ id: LowercaseUUID) { lock.withLock { ids.append(id) } }
    var userIds: [LowercaseUUID] { lock.withLock { ids } }
}

/// A server read that waits until it is cancelled or released.
final class ReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private let ignoresCancellation: Bool
    private var started = false
    private var released = false
    private var cancelled = false

    init(ignoresCancellation: Bool = false) {
        self.ignoresCancellation = ignoresCancellation
    }

    var sawCancellation: Bool { lock.withLock { cancelled } }
    func release() { lock.withLock { released = true } }

    func wait() async throws -> AccountExportDetails {
        lock.withLock { started = true }
        // A hang guard, as in `BuildProbe`: generous, since cancellation reaches here
        // through main-actor hops that wait behind other tests in a parallel run.
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if lock.withLock({ released }) { return MarkdownAccountExportTests.account }
            if !ignoresCancellation, Task.isCancelled {
                lock.withLock { cancelled = true }
                throw CancellationError()
            }
            // In a new task, which does not inherit cancellation: a cancelled task's
            // `Task.sleep` throws at once without suspending, so a gate that ignores
            // cancellation would spin hot on a pool thread and starve every other test's
            // detached work (CI's runner has three).
            await Task { try? await Task.sleep(for: .milliseconds(1)) }.value
        }
        Issue.record("the read was never cancelled or released")
        throw CancellationError()
    }

    func untilStarted() async {
        while !lock.withLock({ started }) { try? await Task.sleep(for: .milliseconds(1)) }
    }
}
