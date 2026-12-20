import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 173-1: restoring a `.yidhan` backup, where it should write. The cases where it must
// not are in `BackupRestoreShouldNotFireTests`.

@MainActor
@Suite("Backup restore", .serialized)
struct BackupRestoreTests {
    /// The web's own backup, opened with the real Argon2id, restores as the web's importer
    /// stores it, and reaches the server with the file's dates.
    @Test func aWebBackupRestoresEveryNoteTagAndLinkAndSyncsWithItsDates() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let web = RestoreKit.web
        let restorer = BackupRestorer(
            session: harness.session, keys: { [holder = harness.holder] in holder.keys },
            keyHolder: harness.holder, now: { RestoreKit.webNow }
        )

        restorer.choose(fileName: "yidhan-backup-fake.yidhan", data: RestoreKit.webFile)
        #expect(restorer.state == .needsPassphrase(fileName: "yidhan-backup-fake.yidhan", error: nil))
        restorer.open(passphrase: web.passphrase)
        await restorer.waitForRun()
        guard case .review(let summary) = restorer.state else {
            Issue.record("expected review, got \(restorer.state)")
            return
        }
        #expect(summary.noteCount == web.notes.count)
        #expect(summary.tagCount == web.tags.count)
        #expect(summary.newTagCount == web.tags.count)
        #expect(summary.createdAt != nil)
        // Nothing is written until the review is confirmed.
        #expect(try harness.store.counts() == (notes: 0, queue: 0))

        restorer.confirm()
        await restorer.waitForRun()
        let links = web.notes.reduce(0) { $0 + $1.tags.count }
        #expect(restorer.state == .done(RestoreWriteResult(notes: web.notes.count, newTags: web.tags.count, links: links)))

        // The library reads what the web importer stores for the same file.
        let library = try harness.libraryNotes()
        #expect(library.count == web.notes.count)
        for expected in web.notes {
            let found = library.filter { $0.title == expected.title && $0.content == expected.content }
            #expect(found.count == 1, "\(expected.title)")
            guard let note = found.first else { continue }
            #expect(note.pinned == expected.pinned, "\(expected.title)")
            #expect(Set(note.tags.map(\.name)) == Set(expected.tags), "\(expected.title)")
            #expect(note.createdAt == RestoreKit.date(expected.createdAt), "\(expected.title)")
            #expect(note.updatedAt == RestoreKit.date(expected.updatedAt), "\(expected.title)")
        }
        let tags = try harness.store.tagList()
        #expect(Set(tags.map { "\($0.name):\($0.color ?? "")" }) == Set(web.tags.map { "\($0.name):\($0.color)" }))

        // Online: it syncs, with the file's dates and pinned state on the server.
        await harness.session.syncAndWait()
        #expect(harness.queue.isEmpty)
        #expect(harness.fake.notes.count == web.notes.count)
        #expect(harness.fake.tags.count == web.tags.count)
        #expect(harness.fake.noteTags.count == links)
        for row in harness.fake.notes {
            let local = try #require(library.first { $0.id.value == row.id })
            #expect(row.title.isEmpty && row.content.isEmpty, "the server row is encrypted only")
            #expect(row.pinned == local.pinned)
            #expect(RestoreKit.date(row.createdAt) == local.createdAt)
            #expect(row.displayUpdatedAt.map(RestoreKit.date) == local.updatedAt)
        }
    }

    @Test func theQueueHoldsTagsThenNotesThenLinksAndLinksWaitBehindTheBarrier() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        await harness.goOffline()
        let restorer = harness.restorer(payload: RestoreKit.payload(count: 2, tags: ["Fake one", "Fake two"]))
        await harness.reviewed(restorer)
        restorer.confirm()
        await restorer.waitForRun()
        #expect(restorer.state == .done(RestoreWriteResult(notes: 2, newTags: 2, links: 4)))

        let queue = harness.queue
        #expect(queue.map { "\($0.entityType) \($0.operation)" } == [
            "tag create", "tag create", "note create", "note create",
            "noteTag add_tag", "noteTag add_tag", "noteTag add_tag", "noteTag add_tag",
        ])
        // The links never share a batch with the notes and tags they depend on.
        let batches = QueueBatches.build(queue)
        let firstLink = try #require(batches.firstIndex { $0.contains { $0.entityType == "noteTag" } })
        #expect(batches[..<firstLink].flatMap { $0 }.count == 4)
        #expect(batches[firstLink...].flatMap { $0 }.allSatisfy { $0.entityType == "noteTag" })

        // Each note create carries the file's pinned state and dates.
        let creates = queue.filter { $0.entityType == "note" }
        for entry in creates {
            let payload = try #require(try JSONSerialization.jsonObject(with: Data(entry.payload.utf8)) as? [String: Any])
            #expect(payload["createdAt"] as? String == "2026-10-01T08:00:00.000Z")
            #expect(payload["updatedAt"] as? String == "2026-10-02T08:00:00.000Z")
            #expect(payload["title"] as? String == "")
            #expect(payload["content"] as? String == "")
            #expect(payload["pinned"] is Bool)
        }
    }

    @Test func anOfflineRestoreQueuesAndSyncsWhenTheDeviceIsBackOnline() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        await harness.goOffline()
        harness.fake.clearLog()
        let restorer = harness.restorer()
        await harness.reviewed(restorer)
        restorer.confirm()
        await restorer.waitForRun()
        await harness.session.settle()
        #expect(restorer.state == .done(RestoreWriteResult(notes: 2, newTags: 1, links: 2)))
        #expect(harness.writeRequests.isEmpty)
        #expect(harness.queue.count == 5)

        harness.reachability.report(true)
        await harness.until { !harness.session.isOffline }
        await harness.session.syncAndWait()
        #expect(harness.queue.isEmpty)
        #expect(harness.fake.notes.count == 2)
        #expect(harness.fake.noteTags.count == 2)
    }

    @Test func aTagAlreadyHereIsMatchedIgnoringCaseAndKeptAsItIs() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let existing = try harness.store.createTag(name: "fake tag", at: Kit.now)
        let restorer = harness.restorer(payload: RestoreKit.payload(count: 1, tags: ["Fake Tag"]))
        await harness.reviewed(restorer)
        guard case .review(let summary) = restorer.state else {
            Issue.record("expected review, got \(restorer.state)")
            return
        }
        #expect(summary.newTagCount == 0)
        restorer.confirm()
        await restorer.waitForRun()
        #expect(restorer.state == .done(RestoreWriteResult(notes: 1, newTags: 0, links: 1)))
        let tags = try harness.store.tagList()
        #expect(tags.map(\.name) == ["fake tag"])
        #expect(try harness.libraryNotes().first?.tags.map(\.id) == [existing.id])
    }

    @Test func tagsThatDifferOnlyInCaseRestoreOntoTheTagTheAccountHas() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let existing = try harness.store.createTag(name: "work", at: Kit.now)
        let restorer = harness.restorer(payload: RestoreKit.payload(count: 1, tags: ["Work", "work"]))
        await harness.reviewed(restorer)
        restorer.confirm()
        await restorer.waitForRun()
        #expect(restorer.state == .done(RestoreWriteResult(notes: 1, newTags: 0, links: 1)))
        #expect(try harness.store.tagList().map(\.id) == [existing.id])
    }

    @Test func restoringTheSameBackupTwiceGivesTwoCopiesAsOnTheWeb() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        for _ in 0..<2 {
            let restorer = harness.restorer(payload: RestoreKit.payload(count: 1))
            await harness.reviewed(restorer)
            restorer.confirm()
            await restorer.waitForRun()
        }
        let notes = try harness.libraryNotes()
        #expect(notes.count == 2)
        #expect(Set(notes.map(\.title)) == ["Fake restored 0"])
        #expect(Set(notes.map(\.id)).count == 2)
        #expect(try harness.store.tagList().count == 1)
    }

    @Test func cancelAtReviewDropsTheFileAndWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let restorer = harness.restorer()
        await harness.reviewed(restorer)
        #expect(restorer.state.isReview)
        restorer.cancel()
        restorer.confirm()
        await restorer.waitForRun()
        #expect(restorer.state == .idle)
        #expect(try harness.store.counts() == (notes: 0, queue: 0))
    }
}
