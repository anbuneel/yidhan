import Foundation
import Testing
@testable import YidhanCore

/// `web-backup-restore.json`, written by `scripts/backup-restore-fixture.mjs` from the
/// web's own code: a `.yidhan` file the web sealed, what the web importer stores for it,
/// payloads it refuses, and what `sanitizeHtml` returns for a set of inputs. The restore
/// must read each the same way.
enum WebBackupRestore {
    static let url = Fixtures.directory.appendingPathComponent("web-backup-restore.json")

    struct Note: Decodable {
        let title: String
        let content: String
        let tags: [String]
        let pinned: Bool
        let createdAt: String
        let updatedAt: String
    }

    struct Tag: Decodable, Equatable {
        let name: String
        let color: String
    }

    struct Backup: Decodable {
        let passphrase: String
        let fileText: String
        let notes: [Note]
        let tags: [Tag]
    }

    struct Accepted: Decodable {
        let name: String
        let payload: String
        let notes: [Note]?
        let noteCount: Int?
        let tags: [Tag]
    }

    struct Filler: Decodable {
        let char: String
        let count: Int
    }

    struct Refused: Decodable {
        let name: String
        let payload: String
        let filler: Filler?
        let stage: String
        let message: String

        /// The payload as the web read it: a long filler is not committed.
        var payloadData: Data {
            guard let filler else { return Data(payload.utf8) }
            let full = payload.replacingOccurrences(of: #""content":"""#, with: #""content":""# + String(repeating: filler.char, count: filler.count) + #"""#)
            return Data(full.utf8)
        }
    }

    struct SanitizerCase: Decodable {
        let name: String
        let input: String
        let output: String
    }

    struct Limits: Decodable {
        let maxFileBytes: Int
        let maxNotes: Int
        let maxTitleLength: Int
        let maxTagNameLength: Int
    }

    struct File: Decodable {
        let now: String
        let limits: Limits
        let backup: Backup
        let accepted: [Accepted]
        let refused: [Refused]
        let sanitizer: [SanitizerCase]
    }

    static let loaded: File = {
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        } catch {
            fatalError("web-backup-restore.json did not load: \(error)")
        }
    }()

    static var now: Date { isoDate(loaded.now) }
}

@Suite struct WebBackupRestoreTests {
    let fixture = WebBackupRestore.loaded

    @Test func limitsAreTheWebImporters() {
        #expect(fixture.limits.maxFileBytes == BackupRestore.maxFileByteCount)
        #expect(fixture.limits.maxNotes == BackupRestorePlan.maxNotes)
        #expect(fixture.limits.maxTitleLength == BackupRestorePlan.maxTitleSlice)
        #expect(fixture.limits.maxTagNameLength == BackupRestorePlan.maxTagNameLength)
    }

    @Test func sanitizerGivesTheWebsText() throws {
        #expect(fixture.sanitizer.count >= 40)
        for entry in fixture.sanitizer {
            let got = try ImportSanitizer.sanitize(entry.input)
            #expect(got == entry.output, "\(entry.name)")
            // Sanitizing twice changes nothing, as on the web.
            #expect(try ImportSanitizer.sanitize(got) == got, "\(entry.name) twice")
        }
    }

    /// The corpus's import cases are the web's sanitizer alone, input to stored form.
    @Test func sanitizerMatchesTheCorpusImportCases() throws {
        let imports = WebNoteCorpus.loaded.cases.filter { $0.source == "import" }
        #expect(!imports.isEmpty)
        for entry in imports {
            #expect(try ImportSanitizer.sanitize(entry.input) == entry.stored, "\(entry.name)")
        }
    }

    /// Every stored form the web's sanitizer made in the note HTML corpus.
    @Test func sanitizerKeepsEveryStoredFormInTheCorpus() throws {
        for entry in WebNoteCorpus.loaded.cases where entry.source != "verbatim" {
            #expect(try ImportSanitizer.sanitize(entry.stored) == entry.stored, "\(entry.source) \(entry.name)")
        }
    }

    @Test func aWebBackupOpensAndReadsAsTheWebImporterStoresIt() throws {
        let backup = fixture.backup
        let payload = try EncryptedBackup.open(fileData: Data(backup.fileText.utf8), passphrase: backup.passphrase)
        let plan = try BackupRestorePlan.read(payload: payload, now: WebBackupRestore.now)
        try expectPlan(plan, notes: backup.notes, tags: backup.tags, name: "backup")
    }

    @Test func everyAcceptedPayloadReadsAsTheWebReadsIt() throws {
        for entry in fixture.accepted {
            let plan = try BackupRestorePlan.read(payload: Data(entry.payload.utf8), now: WebBackupRestore.now)
            if let notes = entry.notes {
                try expectPlan(plan, notes: notes, tags: entry.tags, name: entry.name)
            } else {
                #expect(plan.notes.count == entry.noteCount, "\(entry.name)")
            }
        }
    }

    @Test func everyRefusedPayloadIsRefusedWithTheWebsWords() {
        #expect(fixture.refused.count >= 20)
        for entry in fixture.refused {
            do {
                // The fixture's importer writes into an account with no tags.
                let plan = try BackupRestorePlan.read(payload: entry.payloadData, now: WebBackupRestore.now)
                _ = try BackupRestorePlan.resolveTags(plan.tags, existingNames: [])
                Issue.record("\(entry.name) was read")
            } catch let refusal as BackupRestorePlan.Refusal {
                #expect(refusal.message == entry.message, "\(entry.name)")
                switch refusal {
                case .invalid: #expect(entry.stage == "parse", "\(entry.name)")
                case .cannotWrite: #expect(entry.stage == "write", "\(entry.name)")
                }
            } catch {
                Issue.record("\(entry.name): \(error)")
            }
        }
    }

    private func expectPlan(_ plan: BackupRestorePlan, notes: [WebBackupRestore.Note], tags: [WebBackupRestore.Tag], name: String) throws {
        #expect(plan.tags.map { WebBackupRestore.Tag(name: $0.name, color: $0.color) } == tags, "\(name) tags")
        #expect(plan.notes.count == notes.count, "\(name) count")
        for (index, (got, want)) in zip(plan.notes, notes).enumerated() {
            #expect(got.title == want.title, "\(name) \(index) title")
            #expect(got.content == want.content, "\(name) \(index) content")
            let names = got.tagKeys.compactMap { key in plan.tags.first { $0.key == key }?.key }
            #expect(names == want.tags, "\(name) \(index) tags")
            #expect(got.pinned == want.pinned, "\(name) \(index) pinned")
            #expect(WebTimestamp.string(got.createdAt) == want.createdAt, "\(name) \(index) createdAt")
            #expect(WebTimestamp.string(got.updatedAt) == want.updatedAt, "\(name) \(index) updatedAt")
        }
    }
}
