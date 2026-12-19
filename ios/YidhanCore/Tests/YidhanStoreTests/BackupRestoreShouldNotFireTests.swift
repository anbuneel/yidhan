import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 173-1: restoring a `.yidhan` backup, where it must NOT write. Written before the cases
// where it should (CLAUDE.md, "Test where the feature should not fire").

@MainActor
@Suite("Backup restore: where it should not fire", .serialized)
struct BackupRestoreShouldNotFireTests {
    // MARK: Files it refuses before any passphrase

    @Test func aFileThatIsNotABackupTruncatedOfANewerFormatOrTooLargeIsRefusedWithItsReasonAndWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let file = RestoreKit.webFile
        let newer = Data(RestoreKit.web.fileText.replacingOccurrences(of: #""formatVersion": 1"#, with: #""formatVersion": 2"#).utf8)
        #expect(newer != file)
        let cases: [(String, Data, String)] = [
            ("not a backup", Data("<p>Fake note, not a backup</p>".utf8), EncryptedBackup.Failure.notABackup.message),
            ("a JSON file", Data(#"{"version":2,"notes":[]}"#.utf8), EncryptedBackup.Failure.notABackup.message),
            ("truncated", file.prefix(file.count / 2), EncryptedBackup.Failure.damaged(.unreadable).message),
            ("newer format", newer, EncryptedBackup.Failure.newerVersion.message),
            ("over 10 MB", Data(count: BackupRestore.maxFileByteCount + 1), RestoreCopy.tooLarge),
        ]
        for (name, data, message) in cases {
            let restorer = harness.restorer()
            restorer.choose(fileName: "fake.yidhan", data: data)
            #expect(restorer.state.failure == message, "\(name)")
            // Nothing asks for a passphrase, so nothing can be opened.
            restorer.open(passphrase: "fake backup passphrase 1")
            await restorer.waitForRun()
            #expect(restorer.state.failure == message, "\(name)")
        }
        #expect(try harness.snapshot() == before)
    }

    @Test func aPayloadTheWebRefusesIsRefusedInTheWebsWordsAndWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let restorer = harness.restorer(payload: Data(#"{"version":3,"exportedAt":"2026-12-01T08:00:00.000Z","notes":[],"tags":[]}"#.utf8))
        await harness.reviewed(restorer)
        #expect(restorer.state.failure?.hasPrefix("Nothing was restored. Import failed: ") == true)
        restorer.confirm()
        await restorer.waitForRun()
        #expect(try harness.snapshot() == before)
    }

    @Test func aNewTagWhoseNameIsTakenIsRefusedAtReviewAndAgainAtTheWrite() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let restorer = harness.restorer(payload: RestoreKit.payload(count: 1, tags: ["Home", "home"]))
        await harness.reviewed(restorer)
        #expect(restorer.state.failure == "Nothing was restored. Import failed: A tag with this name already exists")

        // A name cut to 20 units can end in a space: the key keeps it and matches no
        // tag here, but the trimmed name is taken. The store refuses too, so a tag made
        // after the review cannot slip a duplicate past it.
        let nineteen = String(repeating: "a", count: 19)
        _ = try harness.store.createTag(name: nineteen, at: Kit.now)
        let before = try harness.snapshot()
        let payload = RestoreKit.payload(count: 1, tags: [nineteen + " bcd"])
        let trailing = harness.restorer(payload: payload)
        await harness.reviewed(trailing)
        #expect(trailing.state.failure == "Nothing was restored. Import failed: A tag with this name already exists")
        let plan = try BackupRestorePlan.read(payload: payload, now: Kit.now)
        let prepared = try PreparedRestore.prepare(plan, userId: Kit.testUser, keys: Kit.key())
        #expect(throws: BackupRestorePlan.Refusal.cannotWrite("A tag with this name already exists")) {
            try harness.store.restoreBackup(prepared, at: Kit.now)
        }
        #expect(try harness.snapshot() == before)
    }

    @Test func aBackupWithNoNotesSaysSoAndWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let restorer = harness.restorer(payload: RestoreKit.payload(count: 0))
        await harness.reviewed(restorer)
        #expect(restorer.state.failure == RestoreCopy.nothingInIt)
        #expect(try harness.snapshot() == before)
    }

    // MARK: The real open: a wrong passphrase, a changed byte

    @Test func aWrongPassphraseOrAChangedByteOpensNothingAsksAgainAndWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let restorer = BackupRestorer(session: harness.session, keys: { [holder = harness.holder] in holder.keys }, keyHolder: harness.holder)

        restorer.choose(fileName: "fake.yidhan", data: RestoreKit.webFile)
        restorer.open(passphrase: "not the fake passphrase 07")
        await restorer.waitForRun()
        #expect(restorer.state == .needsPassphrase(fileName: "fake.yidhan", error: EncryptedBackup.Failure.wrongPassphrase.message))

        // One byte of the sealed contents changed: the envelope still reads, but the
        // right passphrase cannot open it. AES-GCM cannot tell this from a wrong
        // passphrase, and the web says the same.
        var text = RestoreKit.web.fileText
        let range = try #require(text.range(of: #""ciphertext": ""#))
        let at = text.index(range.upperBound, offsetBy: 10)
        text.replaceSubrange(at...at, with: text[at] == "A" ? "B" : "A")
        restorer.choose(fileName: "changed.yidhan", data: Data(text.utf8))
        restorer.open(passphrase: RestoreKit.web.passphrase)
        await restorer.waitForRun()
        #expect(restorer.state == .needsPassphrase(fileName: "changed.yidhan", error: EncryptedBackup.Failure.wrongPassphrase.message))

        #expect(try harness.snapshot() == before)
    }

    @Test func anEmptyPassphraseIsNotTriedAndConfirmBeforeReviewDoesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let gate = RestoreGate()
        let restorer = harness.restorer(open: { _, _, _ in gate.pass(); throw CancellationError() })
        restorer.confirm()
        restorer.choose(fileName: "fake.yidhan", data: RestoreKit.webFile)
        restorer.confirm()
        restorer.open(passphrase: "")
        #expect(restorer.state == .needsPassphrase(fileName: "fake.yidhan", error: RestoreCopy.enterPassphrase))
        #expect(gate.count == 0)
        #expect(try harness.snapshot() == before)
    }

    // MARK: Lock and sign-out

    @Test func aLockWhileTheBackupOpensEndsTheRestoreAndWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let gate = RestoreGate()
        let payload = RestoreKit.payload()
        let restorer = harness.restorer(open: { data, passphrase, now in
            gate.pass()
            return try RestoreKit.cheapOpen(payload)(data, passphrase, now)
        })
        restorer.choose(fileName: "fake.yidhan", data: RestoreKit.webFile)
        restorer.open(passphrase: "fake backup passphrase 1")
        await gate.untilArrived()

        harness.lock()
        gate.open()
        await restorer.waitForRun()

        #expect(restorer.state == .idle)
        #expect(restorer.isRetired)
        // Nothing starts again on a retired restorer.
        restorer.choose(fileName: "fake.yidhan", data: RestoreKit.webFile)
        #expect(restorer.state == .idle)
        harness.unlock()
        #expect(try harness.snapshot() == before)
    }

    @Test func aLockWhileTheNotesAreEncryptedEndsTheRestoreAndWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let gate = RestoreGate()
        let restorer = harness.restorer(prepare: { plan, userId, keys in
            gate.pass()
            return try RestoreKit.realPrepare(plan, userId, keys)
        })
        await harness.reviewed(restorer)
        #expect(restorer.state.isReview)
        restorer.confirm()
        await gate.untilArrived()

        harness.lock()
        gate.open()
        await restorer.waitForRun()

        #expect(restorer.state == .idle)
        harness.unlock()
        #expect(try harness.snapshot() == before, "all or nothing: no note, tag, link or queue entry")
    }

    @Test func signingOutMidRestoreLeavesNothingQueuedForAnyAccount() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let gate = RestoreGate()
        let restorer = harness.restorer(prepare: { plan, userId, keys in
            gate.pass()
            return try RestoreKit.realPrepare(plan, userId, keys)
        })
        await harness.reviewed(restorer)
        restorer.confirm()
        await gate.untilArrived()
        harness.fake.clearLog()

        harness.signOut()
        gate.open()
        await restorer.waitForRun()

        #expect(restorer.state == .idle)
        #expect(harness.host.session == nil)
        #expect(harness.files().isEmpty, "sign-out deleted the local data; the restore wrote none back")
        #expect(harness.writeRequests.isEmpty)

        // The next sign-in starts clean: no restored note and nothing queued.
        await harness.unlockAndSettle()
        #expect(try harness.store.counts() == (notes: 0, queue: 0))
    }

    // MARK: All or nothing

    @Test func aFailureBetweenTheNotesAndTheLinksRollsTheWholeRestoreBack() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        struct Fault: Error {}
        harness.store.betweenRowAndQueue = { _ in throw Fault() }
        let restorer = harness.restorer()
        await harness.reviewed(restorer)
        restorer.confirm()
        await restorer.waitForRun()
        harness.store.betweenRowAndQueue = nil

        #expect(restorer.state.failure == RestoreCopy.notSaved)
        #expect(try harness.snapshot() == before, "the new tag and notes went back too")
    }

    // MARK: Work already here

    @Test func unsyncedWorkAndALockedNoteAreLeftExactlyAsTheyWere() async throws {
        let harness = try await HostHarness()
        let lockedId = SyncKit.id()
        // Saved under another key: this device cannot open it.
        let sealed = try harness.write.encrypted(lockedId, title: "Fake restored 0", html: "<p>Fake locked</p>", key: Kit.key(9))
        let stamp = harness.fake.nextStamp()
        harness.fake.put(FakeWriteServer.NoteRow(
            userId: Kit.testUser.value, id: lockedId, createdAt: stamp, displayUpdatedAt: stamp, updatedAt: stamp,
            encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash
        ))
        await harness.unlockAndSettle()
        #expect(try harness.libraryNote(lockedId).decryptionFailed)

        // An unsynced note with the same title as one in the backup.
        await harness.goOffline()
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake restored 0", editor)
        #expect(saver.flush(.debounce))
        let unsynced = try #require(harness.libraryNotes().first { !$0.decryptionFailed })
        let lockedBefore = try harness.localRow(lockedId)
        let unsyncedBefore = try harness.localRow(unsynced.id.value)
        let queueBefore = harness.queue

        let restorer = harness.restorer()
        await harness.reviewed(restorer)
        restorer.confirm()
        await restorer.waitForRun()
        #expect(restorer.state == .done(RestoreWriteResult(notes: 2, newTags: 1, links: 2)))

        #expect(try harness.localRow(lockedId) == lockedBefore, "the locked note's row and ciphertext are as they were")
        #expect(try harness.localRow(unsynced.id.value) == unsyncedBefore, "unsynced work is not matched, merged or saved over")
        #expect(Array(harness.queue.prefix(queueBefore.count)) == queueBefore, "the earlier queue is untouched; the restore only adds")
        #expect(try harness.libraryNotes().count == 4)
    }

    // MARK: Another account, or the switch off

    @Test func switchOffTheStoreRefusesARestoreEvenIfAUIBugAsked() throws {
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.testUser, testAccount: TestAccountSetting.none.withSwitchOff, directory: directory)
        let plan = try BackupRestorePlan.read(payload: RestoreKit.payload(), now: Kit.now)
        let prepared = try PreparedRestore.prepare(plan, userId: Kit.testUser, keys: Kit.key())
        #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try store.restoreBackup(prepared, at: Kit.now) }
        #expect(try store.counts().queue == 0)
    }

    @Test func aRestorePreparedForAnotherAccountIsRefused() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let before = try harness.snapshot()
        let plan = try BackupRestorePlan.read(payload: RestoreKit.payload(), now: Kit.now)
        let prepared = try PreparedRestore.prepare(plan, userId: Kit.otherUser, keys: Kit.key())
        #expect(throws: (any Error).self) { try harness.store.restoreBackup(prepared, at: Kit.now) }
        #expect(try harness.snapshot() == before)
    }

    // MARK: The passphrase

    @Test func theBackupPassphraseIsNotKeptByTheRestorer() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let passphrase = "fake canary backup passphrase 173"
        let restorer = harness.restorer()
        await harness.reviewed(restorer, passphrase: passphrase)
        #expect(restorer.state.isReview)
        var seen: [String] = []
        func walk(_ value: Any, depth: Int) {
            guard depth < 6 else { return }
            seen.append(String(describing: value))
            for child in Mirror(reflecting: value).children { walk(child.value, depth: depth + 1) }
        }
        walk(restorer, depth: 0)
        #expect(!seen.contains { $0.contains(passphrase) })
    }
}
