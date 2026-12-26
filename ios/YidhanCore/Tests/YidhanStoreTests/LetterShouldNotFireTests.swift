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

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test(arguments: [TestAccountSetting.none.withSwitchOff, TestAccountSetting(userId: Kit.otherUser).withSwitchOff])
    func switchOffAnotherAccountHasNoLetterServerAndSendsNothing(setting: TestAccountSetting) async throws {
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

    /// With the editing switch read as off.
    @Test func switchOffAGatewayBuiltWithoutTheCheckStillSendsNothingForAnotherAccount() async throws {
        let write = try await WriteHarness.make()
        let base = SupabaseNoteWriteServer(unchecked: write.gateway.client, configuration: write.fake.configuration, urlSession: write.urlSession, userId: Kit.testUser, testAccount: TestAccountSetting.none.withSwitchOff)
        let server = SupabaseLetterServer(unchecked: base)
        let noteId = LowercaseUUID(SyncKit.id())!
        write.fake.clearLog()
        await #expect(throws: LetterFailure.notAllowed) { try await server.letter(noteId: noteId) }
        let letter = try LetterCipher.create(LetterPayload(title: "Fake", content: "<p>Fake</p>", tags: [], sharedAt: Date()))
        let sent = LetterWrite(token: letter.token, encrypted: letter.encrypted, expiresAt: LetterExpiry.standard.expiresAt(from: Date()))
        await #expect(throws: LetterFailure.notAllowed) { try await server.insertLetter(noteId: noteId, sent) }
        await #expect(throws: LetterFailure.notAllowed) { try await server.replaceLetter(id: SyncKit.id(), token: "AAAAAAAAAAAAAAAAAAAAAA", sent) }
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

    /// Notes whose row this sheet may not even read: nothing is sent at all.
    enum Unreadable: String, CaseIterable { case deleted, otherUsers }

    @Test(arguments: Unreadable.allCases)
    func aNoteThatIsGoneOrAnotherAccountsSendsNoRequest(_ kind: Unreadable) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let expected: LetterRefusal
        switch kind {
        case .deleted:
            try harness.sql("DELETE FROM notes WHERE id = ?", [noteId.value])
            expected = .missing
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

    /// Notes that may not get a new letter, but whose row is read so a live letter can
    /// be stopped.
    enum Unshareable: String, CaseIterable {
        case trashed, unsynced, pendingEdit, pendingTagLink, pendingTag, unconfirmed, conflicted, locked
    }

    /// Puts the note in `kind`'s state. Returns the note to share and the refusal.
    private func make(_ kind: Unshareable, _ noteId: LowercaseUUID, in harness: HostHarness) throws -> (LowercaseUUID, LetterRefusal) {
        switch kind {
        case .trashed:
            try harness.sql("UPDATE notes SET deletedAt = 1 WHERE id = ?", [noteId.value])
            return (noteId, .trashed)
        case .unsynced:
            // A new note that has never reached the server.
            return (LowercaseUUID(try SyncKit.createNote(in: harness.store, title: "Fake new", html: "<p>Fake new words</p>"))!, .notSynced)
        case .pendingEdit:
            let note = Kit.existing(LetterKit.html, title: "Fake edited", noteId: noteId)
            try harness.store.apply(Kit.write("Fake edited", "<p>Fake edited words</p>", for: note, key: Kit.key(), at: Date()))
            return (noteId, .notSynced)
        case .pendingTagLink:
            try harness.sql("UPDATE noteTags SET syncStatus = 'pending' WHERE noteId = ?", [noteId.value])
            return (noteId, .notSynced)
        case .pendingTag:
            // The link is synced; the tag row itself is not (a rename waiting to sync).
            try harness.sql("UPDATE tags SET syncStatus = 'pending' WHERE id IN (SELECT tagId FROM noteTags WHERE noteId = ?)", [noteId.value])
            return (noteId, .notSynced)
        case .unconfirmed:
            try harness.sql("UPDATE notes SET confirmedContentHash = NULL WHERE id = ?", [noteId.value])
            return (noteId, .notSynced)
        case .conflicted:
            try harness.sql("UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", [noteId.value])
            return (noteId, .conflict)
        case .locked:
            try harness.sql("UPDATE notes SET encryptedPayload = ? WHERE id = ?", [Data(repeating: 9, count: 48).base64EncodedString(), noteId.value])
            return (noteId, .locked)
        }
    }

    @Test(arguments: Unshareable.allCases)
    func aNoteThatMayNotGetANewLetterSendsNoWrite(_ kind: Unshareable) async throws {
        let harness = try await HostHarness()
        let (noteId, expected) = try make(kind, try await harness.syncedNoteWithTags(), in: harness)
        harness.fake.clearLog()
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.createRefusal == expected)
        await model.create()
        #expect(model.createRefusal == expected)
        #expect(model.link == nil)
        #expect(harness.shareWrites.isEmpty, "no note_shares write for a \(kind) note")
        #expect(harness.shareRequests.map(\.method) == ["GET"], "only the row is read")
        #expect(model.createsStarted == 0)
    }

    /// Review finding 5 (PR #354): stopping a live letter needs no note content. A note
    /// that may not get a new letter can still stop the one it has.
    @Test(arguments: Unshareable.allCases.filter { $0 != .unsynced })
    func aLiveLetterStopsEvenWhenTheNoteMayNotGetANewOne(_ kind: Unshareable) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let first = try harness.letterModel(noteId)
        await first.load()
        await first.create()
        let shown = try ShownLink(try #require(first.link))
        first.close()

        let (_, expected) = try make(kind, noteId, in: harness)
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.state().isLive)
        #expect(model.createRefusal == expected)
        await model.revoke()
        #expect(model.notice == .stopped)
        #expect(model.state() == .revoked)
        #expect(harness.fake.shares.row(noteId: noteId.value)?.revokedAt != nil)
        #expect(harness.fake.shares.fetchShared(token: shown.token.value, noteDeleted: { _ in false }) == nil)
    }

    @Test func aNoteThatStopsBeingShareableWhileTheSheetIsOpenGetsNoLetter() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.createRefusal == nil)
        try harness.sql("UPDATE notes SET deletedAt = 1 WHERE id = ?", [noteId.value])
        harness.fake.clearLog()
        await model.create()
        #expect(model.createRefusal == .trashed)
        #expect(model.phase == .ready)
        #expect(harness.shareRequests.isEmpty)
    }

    @Test func noKeyHeldMeansNoLetter() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let editor = harness.session.openNote(noteId, keys: Kit.key())?.store
        #expect(harness.session.letterSource(noteId, keys: nil, keysUserId: Kit.testUser, editor: editor, editorHoldsUnsavedWords: false) == .refused(.closed))
        #expect(harness.session.letterSource(noteId, keys: Kit.key(), keysUserId: Kit.otherUser, editor: editor, editorHoldsUnsavedWords: false) == .refused(.otherUser))
    }

    /// Review finding (Codex, PR #354): a save that failed or has not run leaves the
    /// stored, synced version behind the words on screen. That version must not be shared.
    @Test func aNoteWhoseEditorHoldsUnsavedWordsSendsNoWrite() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let (saver, _, store) = try harness.editor(noteId)
        saver.title = "Fake words not saved yet"
        #expect(saver.holdsUnsavedWords)
        #expect(harness.session.storedNote(noteId)?.syncStatus == "synced", "the store still holds the old, synced version")
        harness.fake.clearLog()
        let model = try harness.letterModel(noteId, unsavedWords: { saver.holdsUnsavedWords }, editor: store)
        await model.load()
        #expect(model.createRefusal == .unsavedWords)
        await model.create()
        #expect(harness.shareWrites.isEmpty)
        #expect(model.link == nil)
    }

    // MARK: The version on screen

    /// Review finding 3 (PR #354): another device's newer copy is in the store, but the
    /// screen did not take it (it opens read-only on this phone). The letter must not
    /// carry words the reader is not looking at.
    @Test func aNewerCopyTheScreenDidNotTakeIsNotShared() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let (saver, _, store) = try harness.editor(noteId)
        // An alignment written as only an import writes it: outside what this phone's
        // editor edits, so the screen keeps the old version.
        try harness.write.otherDeviceWrites(noteId.value, title: "Fake newer title", html: "<p style=\"text-align:center;\">Fake newer line</p>")
        harness.source.send(try harness.write.upsertEvent(noteId.value))
        await harness.session.engine.settle()
        #expect(harness.session.storedNote(noteId)?.syncStatus == "synced")
        #expect(harness.session.storedNote(noteId)?.contentHash != store.basedOn, "the store holds the newer copy")
        #expect(harness.session.newerCopy(of: noteId, basedOn: store.basedOn, keys: Kit.key()) == nil, "the screen cannot take it")
        #expect(!saver.holdsUnsavedWords)

        harness.fake.clearLog()
        let model = try harness.letterModel(noteId, editor: store)
        await model.load()
        #expect(model.createRefusal == .notOnScreen)
        await model.create()
        #expect(harness.shareWrites.isEmpty)
        #expect(model.link == nil)
        #expect(harness.fake.shares.rows.isEmpty)
    }

    /// The same, when the newer copy arrives while the sheet is open. Once the screen
    /// takes it, the letter carries it.
    @Test func aNewerCopyArrivingWhileTheSheetIsOpenIsNotSharedUntilTheScreenTakesIt() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let (_, _, store) = try harness.editor(noteId)
        let model = try harness.letterModel(noteId, editor: store)
        await model.load()
        #expect(model.createRefusal == nil)

        try harness.write.otherDeviceWrites(noteId.value, title: "Fake newer title", html: "<p>Fake newer words</p>")
        harness.source.send(try harness.write.upsertEvent(noteId.value))
        await harness.session.engine.settle()
        harness.fake.clearLog()
        await model.create()
        #expect(model.createRefusal == .notOnScreen)
        #expect(harness.shareWrites.isEmpty)
        #expect(model.link == nil)

        // The screen shows the newer copy (`SyncedNotes.storeChanged`).
        let newer = try #require(harness.session.newerCopy(of: noteId, basedOn: store.basedOn, keys: Kit.key()))
        store.adopt(contentHash: newer.contentHash)
        await model.sourceChanged()
        #expect(model.createRefusal == nil)
        await model.create()
        let shown = try ShownLink(try #require(model.link))
        let row = try #require(harness.fake.shares.row(noteId: noteId.value))
        #expect(try LetterCipher.decrypt(row.sealed, token: shown.token, key: shown.key).title == "Fake newer title")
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

    /// Review finding 2 (PR #354): two "Try again" taps must not start two reads, and a
    /// late reply must not clear a link made after it.
    @Test func twoLoadsAtOnceSendOneReadAndNoLateReplyClearsANewLink() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        harness.fake.clearLog()
        // Holds a second row read, if one is ever sent while the loads run.
        let gets = Counter(), disarmed = Counter()
        let held = harness.fake.hold { request in
            guard request.table == "note_shares", request.method == "GET", disarmed.value == 0 else { return false }
            gets.add()
            return gets.value == 2
        }
        let first = Task { await model.load() }
        let second = Task { await model.load() }
        await first.value
        disarmed.add()
        #expect(harness.shareRequests.count == 1, "one read for two taps")
        #expect(model.phase == .ready)

        await model.create()
        let link = try #require(model.link)
        held.open()
        await second.value
        #expect(model.link == link, "no older reply clears the new link")
        #expect(model.phase == .ready)
        #expect(model.state().isLive)
    }

    /// Review finding 6 (PR #354): "Make a new link" replaces only the letter this sheet
    /// read. Another device's newer letter is shown, not overwritten.
    @Test func makeANewLinkOverAnotherDevicesNewerLetterOverwritesNothing() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let mine = try ShownLink(try #require(model.link))
        let ends = VaultTime.isoString(Date().addingTimeInterval(3 * 86_400))
        harness.fake.shares.change(noteId: noteId.value) { $0.token = "OtherDeviceToken000000"; $0.payload = "b3RoZXI="; $0.expiresAt = ends }
        harness.fake.clearLog()
        await model.create()
        #expect(model.problem == .changedElsewhere)
        #expect(model.link == nil)
        #expect(!model.holdsKey)
        #expect(model.row?.token == "OtherDeviceToken000000")
        let row = try #require(harness.fake.shares.row(noteId: noteId.value))
        #expect(row.token == "OtherDeviceToken000000", "the other device's letter still opens")
        #expect(row.payload == "b3RoZXI=")
        let patch = try #require(harness.shareWrites.first)
        #expect(patch.value("share_token") == "eq.\(mine.token.value)", "the replace names the token this sheet read")
        #expect(harness.shareWrites.count == 1, "no second write")

        // Seen now: the next tap replaces it on purpose.
        await model.create()
        #expect(model.link != nil)
        #expect(model.notice == .replaced)
    }

    @Test func aCreateThatFindsALetterItDidNotKnowShowsItAndOverwritesNothing() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.state() == .none)
        // Another device shares the note after this sheet read the row.
        let ends = VaultTime.isoString(Date().addingTimeInterval(3 * 86_400))
        harness.fake.shares.put(.init(
            id: SyncKit.id(), noteId: noteId.value, userId: Kit.testUser.value, token: "OtherDeviceToken000000",
            payload: "b3RoZXI=", iv: "ZmFrZWZha2VmYWtl", version: 1, expiresAt: ends, revokedAt: nil, createdAt: ends
        ))
        harness.fake.clearLog()
        await model.create()
        #expect(model.problem == .changedElsewhere)
        #expect(model.notice == nil)
        #expect(model.link == nil)
        #expect(model.state().isLive)
        #expect(model.row?.token == "OtherDeviceToken000000")
        #expect(harness.fake.shares.row(noteId: noteId.value)?.token == "OtherDeviceToken000000")
        #expect(harness.shareWrites.map(\.method) == ["POST"], "the insert only, no replace after the 23505")
    }

    /// Review finding 7 (PR #354): a retry builds a new letter when the tags changed,
    /// since the content hash covers the title and words only.
    @Test func aRetryAfterTheTagsChangedCarriesTheNewTags() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        harness.fake.script(.failure(URLError(.networkConnectionLost)), when: { $0.table == "note_shares" && $0.method == "POST" })
        await model.create()
        #expect(model.problem == .offline)
        #expect(model.holdsKey)
        let firstToken = try #require(harness.shareWrites.first?.bodyObject?["share_token"] as? String)

        // Another device renamed a tag, and the rename synced here.
        try harness.sql("UPDATE tags SET name = 'renamed' WHERE name = 'quiet'")
        await model.create()
        let shown = try ShownLink(try #require(model.link))
        #expect(shown.token.value != firstToken, "a new letter, not the pending one")
        let row = try #require(harness.fake.shares.row(noteId: noteId.value))
        let payload = try LetterCipher.decrypt(row.sealed, token: shown.token, key: shown.key)
        #expect(payload.tags.map(\.name) == ["letters", "renamed"])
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

    /// An answer that says nothing about whether the letter is stored.
    enum UnclearAnswer: String, CaseIterable {
        /// The letter was saved, and the read after it was refused.
        case readBackRefused
        /// The letter was saved, and the server was in trouble at the read after it.
        case readBackFailed
        /// The write's own answer was a gateway error, after the row was stored.
        case writeAnsweredByAGateway
    }

    /// The letter is out there and only this sheet has its key. Dropping the key leaves a
    /// live letter nobody can open, so the retry must show the same link.
    @Test(arguments: UnclearAnswer.allCases)
    func aSavedLetterWhoseAnswerIsNoGoodKeepsItsKey(_ answer: UnclearAnswer) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        let shares = harness.fake.shares
        switch answer {
        case .readBackRefused:
            harness.fake.script(.response(status: 403, data: Data(#"{"code":"42501","message":"fake"}"#.utf8)), when: { $0.table == "note_shares" && $0.method == "GET" && !shares.rows.isEmpty })
        case .readBackFailed:
            harness.fake.script(.response(status: 500, data: Data(#"{"message":"fake"}"#.utf8)), when: { $0.table == "note_shares" && $0.method == "GET" && !shares.rows.isEmpty })
        case .writeAnsweredByAGateway:
            shares.answerAfterApplying(.response(status: 504, data: Data("<html>fake</html>".utf8))) { $0.method == "POST" }
        }
        await model.create()
        #expect(model.link == nil)
        #expect(model.problem == .couldNotCreate)
        #expect(model.holdsKey, "the letter is kept for the retry")
        #expect(!model.mayChangeExpiry, "nothing changes while no one knows whether it is there")
        let stored = try #require(shares.row(noteId: noteId.value))

        harness.fake.clearLog()
        await model.create()
        let shown = try ShownLink(try #require(model.link))
        #expect(shown.token.value == stored.token, "the link shown is the one stored")
        #expect(harness.shareWrites.isEmpty, "the retry found its letter and wrote nothing")
        #expect(shares.tokensSeen == [stored.token], "one token, one key")
        #expect(try LetterCipher.decrypt(stored.sealed, token: shown.token, key: shown.key).title == LetterKit.title)
        #expect(!model.holdsKey)
    }

    /// The retry's own first read fails too. That says nothing about the letter either.
    @Test func aRetryWhoseReadIsRefusedStillKeepsTheKey() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        harness.fake.shares.loseReplyAfterApplying { $0.method == "POST" }
        await model.create()
        harness.fake.script(.response(status: 403, data: Data(#"{"code":"42501","message":"fake"}"#.utf8)), when: { $0.table == "note_shares" && $0.method == "GET" })
        await model.create()
        #expect(model.problem == .couldNotCreate)
        #expect(model.holdsKey)

        await model.create()
        let shown = try ShownLink(try #require(model.link))
        #expect(harness.fake.shares.tokensSeen == [shown.token.value])
    }

    /// Another letter is wanted after one whose answer was lost: the row holds this
    /// sheet's own last letter, not another device's, so the new one goes over it.
    @Test func anotherLetterAfterALostAnswerReplacesThisSheetsOwn() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        harness.fake.shares.loseReplyAfterApplying { $0.method == "POST" }
        await model.create()
        let first = try #require(harness.fake.shares.row(noteId: noteId.value)).token

        model.expiry = .oneDay
        await model.create()
        #expect(model.problem == nil)
        let shown = try ShownLink(try #require(model.link))
        #expect(shown.token.value != first)
        #expect(harness.fake.shares.row(noteId: noteId.value)?.token == shown.token.value)
    }

    /// Where the key must go: the server said no, so this letter is not stored.
    @Test func aLetterTheServerRefusedKeepsNoKey() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        harness.fake.script(.response(status: 403, data: Data(#"{"code":"42501","message":"fake"}"#.utf8)), when: { $0.table == "note_shares" && $0.method == "POST" })
        await model.create()
        #expect(model.problem == .couldNotCreate)
        #expect(!model.holdsKey)
        #expect(harness.fake.shares.rows.isEmpty)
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
