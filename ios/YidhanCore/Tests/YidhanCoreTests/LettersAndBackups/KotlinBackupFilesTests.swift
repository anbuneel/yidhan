import Foundation
import Testing
@testable import YidhanCore

/// Restores `kotlin-backup-files.json`: `.yidhan` files the Android app's writer made
/// (`BackupWriterTest.kt`), with the notes the web and this app must read from them.
@Suite("Backup: Kotlin-written files") struct KotlinBackupFilesTests {
    struct File: Decodable {
        let noteCount: Int
        let fileText: String
    }

    struct Case: Decodable {
        let name: String
        let passphrase: String
        let files: [File]
        let expectedNotes: [WebBackupRestore.Note]
    }

    struct Fixture: Decodable {
        let exportedAt: String
        let cases: [Case]
    }

    @Test func everyFileOpensAndGivesBackEveryNote() throws {
        let url = Fixtures.directory.appendingPathComponent("kotlin-backup-files.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.cases.count == 2)
        for testCase in fixture.cases {
            var notes: [BackupRestorePlan.Note] = []
            for file in testCase.files {
                let data = Data(file.fileText.utf8)
                #expect(try EncryptedBackup.readEnvelope(fileData: data).createdAt == fixture.exportedAt)
                let payload = try EncryptedBackup.open(fileData: data, passphrase: testCase.passphrase)
                let plan = try BackupRestorePlan.read(payload: payload, now: Date())
                #expect(plan.notes.count == file.noteCount, "\(testCase.name)")
                notes += plan.notes
            }
            #expect(notes.count == testCase.expectedNotes.count, "\(testCase.name)")
            for (got, want) in zip(notes, testCase.expectedNotes) {
                #expect(got.title == want.title)
                #expect(got.content == want.content)
                #expect(got.tagKeys == want.tags)
                #expect(got.pinned == want.pinned)
                #expect(WebTimestamp.string(got.createdAt) == want.createdAt)
                #expect(WebTimestamp.string(got.updatedAt) == want.updatedAt)
            }
        }
    }
}
