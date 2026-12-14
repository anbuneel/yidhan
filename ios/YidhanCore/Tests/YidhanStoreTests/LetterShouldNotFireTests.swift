import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 172-3: letters, where they must NOT fire. Written before the cases where they should
// (CLAUDE.md, "Test where the feature should not fire").

@MainActor
@Suite("Letters: where they should not fire", .serialized)
struct LetterShouldNotFireTests {
    // MARK: Another account

    @Test(arguments: [TestAccountSetting.none, TestAccountSetting(userId: Kit.otherUser)])
    func anotherAccountHasNoLetterServerAndSendsNothing(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.fake.clearLog()
        #expect(!harness.unlock())
        // No sync session, so no letter server and no share control.
        #expect(harness.host.session?.letterServer == nil)
        // The gateway itself refuses to be built for this account.
        #expect(throws: SupabaseNoteWriteServer.BuildError.editingNotAllowed) {
            try harness.write.letters(user: Kit.testUser, testAccount: setting)
        }
        #expect(harness.shareRequests.isEmpty)
    }

    @Test func aGatewayBuiltWithoutTheCheckStillSendsNothingForAnotherAccount() async throws {
        let write = try await WriteHarness.make()
        let base = SupabaseNoteWriteServer(unchecked: write.gateway.client, configuration: write.fake.configuration, urlSession: write.urlSession, userId: Kit.testUser, testAccount: .none)
        let server = SupabaseLetterServer(unchecked: base)
        let noteId = LowercaseUUID(SyncKit.id())!
        write.fake.clearLog()
        await #expect(throws: LetterFailure.notAllowed) { try await server.letter(noteId: noteId) }
        await #expect(throws: LetterFailure.notAllowed) { try await server.letterId(noteId: noteId) }
        await #expect(throws: LetterFailure.notAllowed) { try await server.revokeLetter(noteId: noteId, token: "AAAAAAAAAAAAAAAAAAAAAA", at: "2026-12-14T00:00:00.000Z") }
        #expect(write.fake.requests.isEmpty)
    }

    @Test func anotherSignedInAccountIsRefusedBeforeAnyRequest() async throws {
        let write = try await WriteHarness.make()
        let server = try write.letters()
        // The stored session now belongs to someone else.
        try await write.signIn(other: true)
        write.fake.clearLog()
        await #expect(throws: LetterFailure.sessionEnded) { try await server.letter(noteId: LowercaseUUID(SyncKit.id())!) }
        #expect(write.fake.restRequests.isEmpty)
    }

    // MARK: Notes that may not be shared

    enum Unshareable: String, CaseIterable {
        case deleted, trashed, unsynced, pendingEdit, pendingTag, unconfirmed, conflicted, locked, otherUsers
    }

    @Test(arguments: Unshareable.allCases)
    func aNoteThatMayNotBeSharedSendsNoRequest(_ kind: Unshareable) async throws {
        let harness = try await HostHarness()
        var noteId = try await harness.syncedNoteWithTags()
        let expected: LetterRefusal
        switch kind {
        case .deleted:
            try harness.sql("DELETE FROM notes WHERE id = ?", [noteId.value])
            expected = .missing
        case .trashed:
            try harness.sql("UPDATE notes SET deletedAt = 1 WHERE id = ?", [noteId.value])
            expected = .trashed
        case .unsynced:
            // A new note that has never reached the server.
            noteId = LowercaseUUID(try SyncKit.createNote(in: harness.store, title: "Fake new", html: "<p>Fake new words</p>"))!
            expected = .notSynced
        case .pendingEdit:
            let note = Kit.existing(LetterKit.html, title: "Fake edited", noteId: noteId)
            try harness.store.apply(Kit.write("Fake edited", "<p>Fake edited words</p>", for: note, key: Kit.key(), at: Date()))
            expected = .notSynced
        case .pendingTag:
            try harness.sql("UPDATE noteTags SET syncStatus = 'pending' WHERE noteId = ?", [noteId.value])
            expected = .notSynced
        case .unconfirmed:
            try harness.sql("UPDATE notes SET confirmedContentHash = NULL WHERE id = ?", [noteId.value])
            expected = .notSynced
        case .conflicted:
            try harness.sql("UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", [noteId.value])
            expected = .conflict
        case .locked:
            try harness.sql("UPDATE notes SET encryptedPayload = ? WHERE id = ?", [Data(repeating: 9, count: 48).base64EncodedString(), noteId.value])
            expected = .locked
        case .otherUsers:
            try harness.sql("UPDATE notes SET userId = ? WHERE id = ?", [Kit.otherUser.value, noteId.value])
            expected = .otherUser
        }
        harness.fake.clearLog()
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.phase == .refused(expected))
        await model.create()
        await model.revoke()
        #expect(model.phase == .refused(expected))
        #expect(model.link == nil)
        #expect(harness.shareRequests.isEmpty, "no note_shares request for a \(kind) note")
        #expect(model.createsStarted == 0)
    }

    @Test func aNoteThatStopsBeingShareableWhileTheSheetIsOpenIsRefused() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.phase == .ready)
        try harness.sql("UPDATE notes SET deletedAt = 1 WHERE id = ?", [noteId.value])
        harness.fake.clearLog()
        await model.create()
        #expect(model.phase == .refused(.trashed))
        #expect(harness.shareRequests.isEmpty)
    }

    @Test func noKeyHeldMeansNoLetter() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        #expect(harness.session.letterSource(noteId, keys: nil, keysUserId: Kit.testUser, editorHoldsUnsavedWords: false) == .refused(.closed))
        #expect(harness.session.letterSource(noteId, keys: Kit.key(), keysUserId: Kit.otherUser, editorHoldsUnsavedWords: false) == .refused(.otherUser))
    }

    /// Review finding (Codex, PR #354): a save that failed or has not run leaves the
    /// stored, synced version behind the words on screen. That version must not be shared.
    @Test func aNoteWhoseEditorHoldsUnsavedWordsSendsNoRequest() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let (saver, _, _) = try harness.editor(noteId)
        saver.title = "Fake words not saved yet"
        #expect(saver.holdsUnsavedWords)
        #expect(harness.session.storedNote(noteId)?.syncStatus == "synced", "the store still holds the old, synced version")
        harness.fake.clearLog()
        let model = try harness.letterModel(noteId, unsavedWords: { saver.holdsUnsavedWords })
        await model.load()
        #expect(model.phase == .refused(.unsavedWords))
        await model.create()
        #expect(harness.shareRequests.isEmpty)
        #expect(model.link == nil)
    }

    // MARK: Expiry

    @Test(arguments: [0, 2, 3, 14, 29, 31, 60, -1, -7, Int.max, Int.min])
    func anExpiryOtherThanOneSevenOrThirtyCannotBeBuilt(_ days: Int) {
        #expect(LetterExpiry(days: days) == nil)
    }

    @Test func everyExpirySentIsOneSevenOrThirtyDaysFromNow() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let now = Date(timeIntervalSince1970: TimeInterval(Int(Date().timeIntervalSince1970)))
        let model = try harness.letterModel(noteId, now: { now })
        await model.load()
        for expiry in LetterExpiry.allCases {
            model.expiry = expiry
            await model.create()
            #expect(model.problem == nil)
        }
        let sent = harness.shareWrites.compactMap { $0.bodyObject?["expires_at"] as? String }
        #expect(sent == [1, 7, 30].map { VaultTime.isoString(now.addingTimeInterval(TimeInterval($0) * 86_400)) })
    }

    // MARK: The key

    @Test func theKeyAndLinkNeverLeaveInARequestAnErrorOrTheDatabase() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        model.includesTitle = true
        await model.create()
        let link = try #require(model.link)
        let shown = try ShownLink(link)
        let keyBytes = try shown.key.storage.withBytes { Data($0) }
        // Every form the key could travel in.
        let forms = [shown.fragment, keyBytes.base64EncodedString(), keyBytes.map { String(format: "%02x", $0) }.joined(), "#k="]
        for request in harness.fake.requests {
            let text = [request.method, request.path, request.rawQuery, String(decoding: request.body, as: UTF8.self)]
                + request.headers.map { "\($0.key): \($0.value)" }
            for form in forms {
                #expect(!text.contains { $0.contains(form) }, "the key appeared in \(request.method) \(request.path)")
            }
            #expect(!request.body.contains(keyBytes), "raw key bytes in a body")
        }
        // The database files on disk.
        let files = harness.files().filter { path in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
        #expect(files.contains { $0.hasSuffix(".sqlite") })
        for path in files {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            for form in forms + [link] {
                #expect(bytes.range(of: Data(form.utf8)) == nil, "\(path) holds the key or link")
            }
            #expect(bytes.range(of: keyBytes) == nil)
        }
        // Nothing of the link stays once the sheet closes.
        model.close()
        #expect(model.link == nil)
        #expect(!model.holdsKey)
    }

    @Test func aServerErrorCarriesNoServerTextNoTokenAndNoKey() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        // The server echoes the token and some text back in its error.
        var echoed = ""
        harness.fake.script(.pgError(400, code: "XX000", message: "secret server words"), when: { request in
            guard request.table == "note_shares", request.method == "POST" else { return false }
            echoed = request.bodyObject?["share_token"] as? String ?? ""
            return true
        })
        await model.create()
        #expect(model.problem == .couldNotCreate)
        let words = LetterCopy.problem(try #require(model.problem))
        #expect(!words.contains("secret"))
        #expect(!echoed.isEmpty && !words.contains(echoed))
        #expect(!String(describing: model.problem as Any).contains(echoed))
        // A gateway error has no payload to carry text in.
        let server = try harness.write.letters()
        harness.fake.script(.pgError(400, code: "XX000", message: "secret server words \(echoed)"), when: { $0.table == "note_shares" })
        do {
            _ = try await server.letter(noteId: noteId)
            Issue.record("expected a failure")
        } catch {
            #expect(error as? LetterFailure == .server)
            #expect(!String(describing: error).contains("secret"))
            #expect(!String(reflecting: error).contains(echoed))
        }
    }

    // MARK: Twice, late, and lost

    @Test func aDoubleTapSendsOneWrite() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        harness.fake.clearLog()
        async let first: Void = model.create()
        async let second: Void = model.create()
        _ = await (first, second)
        await model.create() // a third, after the first finished, makes a new link: one more write
        #expect(model.createsStarted == 2)
        #expect(harness.shareWrites.count == 2)
        #expect(harness.fake.shares.rows.count == 1)
    }

    @Test func aLostReplyAndARetryLeaveOneKeyInPlay() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        harness.fake.shares.loseReplyAfterApplying { $0.method == "POST" }
        await model.create()
        #expect(model.problem == .offline)
        #expect(model.link == nil)
        #expect(model.holdsKey, "the letter is kept for the retry")
        let stored = try #require(harness.fake.shares.row(noteId: noteId.value))

        harness.fake.clearLog()
        await model.create()
        let link = try #require(model.link)
        let shown = try ShownLink(link)
        #expect(shown.token.value == stored.token, "the link shown is the one stored")
        #expect(harness.shareWrites.isEmpty, "the retry found its letter and wrote nothing")
        #expect(harness.fake.shares.tokensSeen == [stored.token])
        #expect(try LetterCipher.decrypt(stored.sealed, token: shown.token, key: shown.key).title == LetterKit.title)
    }

    @Test func aWriteThatNeverLandedIsRetriedWithTheSameLetter() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        harness.fake.script(.failure(URLError(.networkConnectionLost)), when: { $0.table == "note_shares" && $0.method == "POST" })
        await model.create()
        #expect(model.problem == .offline)
        #expect(harness.fake.shares.rows.isEmpty)
        let firstToken = try #require(harness.shareWrites.first?.bodyObject?["share_token"] as? String)

        await model.create()
        let shown = try ShownLink(try #require(model.link))
        #expect(shown.token.value == firstToken)
        #expect(harness.fake.shares.tokensSeen == [firstToken], "one token, one key")
    }

    @Test func aRowChangedBetweenTheWriteAndTheReadBackShowsNoLink() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        // Another device replaces the row just after this write lands.
        let writes = Counter()
        harness.fake.beforeHandling = { [weak fake = harness.fake] request in
            guard request.table == "note_shares", request.method == "GET", request.value("select") == "*" else { return }
            guard let fake, writes.value == 0, !fake.shares.rows.isEmpty else { return }
            writes.add()
            fake.shares.change(noteId: noteId.value) { $0.token = "OtherDeviceToken000000"; $0.payload = "b3RoZXI=" }
        }
        await model.create()
        #expect(model.link == nil)
        #expect(model.problem == .changedElsewhere)
        #expect(!model.holdsKey)
        #expect(model.row?.token == "OtherDeviceToken000000")
    }

    // MARK: Lock, auto-lock and sign-out

    enum Ending: String, CaseIterable { case lock, signOut, closeSheet }

    @Test(arguments: Ending.allCases)
    func endingWithTheSheetOpenDropsTheLinkAndALateReplyChangesNothing(_ ending: Ending) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()

        // A link on screen goes.
        await model.create()
        #expect(model.link != nil)

        // A write in flight: its reply arrives after the ending.
        let held = harness.fake.hold(when: { $0.table == "note_shares" && $0.method == "PATCH" })
        let running = Task { await model.create() }
        await held.untilArrived()
        #expect(model.holdsKey)
        switch ending {
        case .lock: harness.lock()
        case .signOut: harness.signOut()
        case .closeSheet: model.close()
        }
        #expect(model.isClosed)
        #expect(model.link == nil)
        #expect(model.row == nil)
        #expect(!model.holdsKey, "the key is wiped at once")
        held.open()
        await running.value
        #expect(model.isClosed)
        #expect(model.link == nil)
        #expect(model.problem == nil)
        // Nothing more is sent: no read-back after the late reply.
        let count = harness.shareRequests.count
        await model.load()
        await model.create()
        #expect(harness.shareRequests.count == count)
    }

    @Test func aSheetOpenedAfterTheKeyClearedIsClosed() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let server = try #require(harness.session.letterServer)
        harness.holder.clear()
        let model = LetterSheetModel(noteId: noteId, server: server, origin: LetterKit.origin, source: { .refused(.closed) }, keyHolder: harness.holder)
        #expect(model.isClosed)
    }

    // MARK: The clock rule

    @Test func aThirtyDayLetterRefusedByTheCapSaysSoAndDoesNotLoop() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        // The phone's clock runs an hour ahead of the server's.
        harness.fake.shares.serverNow = { Date().addingTimeInterval(-3600) }
        let model = try harness.letterModel(noteId)
        await model.load()
        model.expiry = .thirtyDays
        harness.fake.clearLog()
        await model.create()
        #expect(model.problem == .clockAhead)
        #expect(model.link == nil)
        #expect(!model.holdsKey)
        #expect(harness.shareWrites.count == 1, "one write, no automatic retry")
        #expect(harness.fake.shares.rows.isEmpty)

        // The user picks 7 days.
        model.expiry = .sevenDays
        await model.create()
        #expect(model.problem == nil)
        #expect(model.link != nil)
    }

    @Test func aCapRefusalOnAShorterLetterIsAPlainFailure() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        harness.fake.shares.serverNow = { Date().addingTimeInterval(-25 * 86_400) }
        let model = try harness.letterModel(noteId)
        await model.load()
        model.expiry = .sevenDays
        await model.create()
        #expect(model.problem == .couldNotCreate)
        #expect(harness.shareWrites.count == 1)
    }

    // MARK: Offline

    @Test func offlineCreateAndRevokeFailPlainlyAndQueueNothing() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        model.close()

        let queued = harness.store.queueEntriesOrEmpty.count
        let reopened = try harness.letterModel(noteId)
        harness.fake.script(.failure(URLError(.notConnectedToInternet)), when: { $0.table == "note_shares" })
        await reopened.load()
        #expect(reopened.phase == .loadFailed(.offline))

        await reopened.load()
        #expect(reopened.state().isLive)
        harness.fake.script(.failure(URLError(.notConnectedToInternet)), when: { $0.table == "note_shares" })
        await reopened.create()
        #expect(reopened.problem == .offline)
        harness.fake.script(.failure(URLError(.notConnectedToInternet)), when: { $0.table == "note_shares" })
        await reopened.revoke()
        #expect(reopened.problem == .offline)
        #expect(reopened.state().isLive)
        #expect(harness.fake.shares.row(noteId: noteId.value)?.revokedAt == nil)
        #expect(harness.store.queueEntriesOrEmpty.count == queued, "letters are not in the sync queue")
        #expect(try harness.store.queueEntries().allSatisfy { $0.entityType != "noteShare" })
    }

    // MARK: Revoke against another device

    @Test func revokingARowAnotherDeviceAlreadyRevokedShowsItStopped() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        harness.fake.shares.change(noteId: noteId.value) { $0.revokedAt = "2026-12-14T01:00:00.000Z" }
        await model.revoke()
        #expect(model.state() == .revoked)
        #expect(model.notice == .stopped)
        #expect(model.link == nil)
        // The other device's time is kept.
        #expect(harness.fake.shares.row(noteId: noteId.value)?.revokedAt == "2026-12-14T01:00:00.000Z")
    }

    @Test func revokingARowAnotherDeviceReplacedLeavesTheNewLetterLive() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let ends = VaultTime.isoString(Date().addingTimeInterval(86_400))
        harness.fake.shares.change(noteId: noteId.value) { $0.token = "OtherDeviceToken000000"; $0.expiresAt = ends }
        await model.revoke()
        #expect(model.problem == .changedElsewhere)
        #expect(model.state().isLive)
        #expect(model.link == nil, "the shown link no longer opens")
        let row = try #require(harness.fake.shares.row(noteId: noteId.value))
        #expect(row.token == "OtherDeviceToken000000")
        #expect(row.revokedAt == nil, "the other device's letter is not stopped")
    }
}
