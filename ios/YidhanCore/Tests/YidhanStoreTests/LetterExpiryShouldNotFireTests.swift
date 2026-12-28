import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Changing a live letter's expiry: where it must NOT fire. Written before the cases
// where it should (CLAUDE.md, "Test where the feature should not fire").

@MainActor
@Suite("Letter expiry: where it should not fire", .serialized)
struct LetterExpiryShouldNotFireTests {
    // MARK: Another account

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test(arguments: [TestAccountSetting.none.withSwitchOff, TestAccountSetting(userId: Kit.otherUser).withSwitchOff])
    func switchOffAnotherAccountHasNoControlAndSendsNothing(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.fake.clearLog()
        #expect(!harness.unlock())
        #expect(harness.host.session?.letterServer == nil, "no gateway, so no sheet and no control")
        #expect(harness.shareRequests.isEmpty)
    }

    /// With the editing switch read as off.
    @Test func switchOffAGatewayBuiltWithoutTheCheckRefusesTheChangeBeforeAnyRequest() async throws {
        let write = try await WriteHarness.make()
        let base = SupabaseNoteWriteServer(unchecked: write.gateway.client, configuration: write.fake.configuration, urlSession: write.urlSession, userId: Kit.testUser, testAccount: TestAccountSetting.none.withSwitchOff)
        let server = SupabaseLetterServer(unchecked: base)
        write.fake.clearLog()
        await #expect(throws: LetterFailure.notAllowed) {
            try await server.changeLetterExpiry(noteId: LowercaseUUID(SyncKit.id())!, token: "AAAAAAAAAAAAAAAAAAAAAA", LetterExpiryChange(.oneDay, now: Date()))
        }
        #expect(write.fake.requests.isEmpty)
    }

    // MARK: A letter that is not live

    enum Ended: String, CaseIterable { case revoked, expired }

    private func end(_ kind: Ended, _ noteId: LowercaseUUID, in harness: HostHarness) {
        harness.fake.shares.change(noteId: noteId.value) {
            switch kind {
            case .revoked: $0.revokedAt = VaultTime.isoString(Date().addingTimeInterval(-60))
            case .expired: $0.expiresAt = VaultTime.isoString(Date().addingTimeInterval(-60))
            }
        }
    }

    @Test(arguments: Ended.allCases)
    func aLetterThatIsNotLiveHasNoControlAndSendsNothing(_ kind: Ended) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        _ = try await harness.liveLetter(noteId)
        end(kind, noteId, in: harness)
        let before = harness.fake.shares.row(noteId: noteId.value)

        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(!model.state().isLive)
        #expect(!model.mayChangeExpiry)
        harness.fake.clearLog()
        for expiry in LetterExpiry.allCases { await model.changeExpiry(to: expiry) }
        #expect(harness.shareRequests.isEmpty)
        #expect(model.expiryChangesStarted == 0)
        #expect(harness.fake.shares.row(noteId: noteId.value) == before)
    }

    /// The sheet read a live letter. Before the tap, another device stopped it, it
    /// expired, or another device made a new one. The request matches no row, so nothing
    /// changes, and the sheet reads the row and shows it as it is.
    enum Elsewhere: String, CaseIterable { case revoked, expired, replaced }

    @Test(arguments: Elsewhere.allCases)
    func aStaleSheetChangesNothingAndCorrectsItself(_ kind: Elsewhere) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let link = try #require(model.link)
        #expect(model.mayChangeExpiry)

        switch kind {
        case .revoked: end(.revoked, noteId, in: harness)
        case .expired: end(.expired, noteId, in: harness)
        case .replaced:
            harness.fake.shares.change(noteId: noteId.value) {
                $0.token = "OtherDeviceToken000000"
                $0.expiresAt = VaultTime.isoString(Date().addingTimeInterval(3 * 86_400))
            }
        }
        let theirs = harness.fake.shares.row(noteId: noteId.value)
        harness.fake.clearLog()
        await model.changeExpiry(to: .thirtyDays)

        #expect(harness.fake.shares.row(noteId: noteId.value) == theirs, "the row is as the other device left it")
        #expect(harness.shareRequests.map(\.method) == ["PATCH", "GET"], "one try, then the row is read")
        #expect(model.row?.token == theirs?.token && model.row?.expiresAt == theirs?.expiresAt && model.row?.revokedAt == theirs?.revokedAt)
        #expect(model.phase == .ready)
        switch kind {
        case .revoked:
            #expect(model.state() == .revoked)
            #expect(model.problem == .couldNotChangeExpiry)
        case .expired:
            guard case .expired = model.state() else { Issue.record("not shown as expired: \(model.state())"); return }
            #expect(model.problem == .couldNotChangeExpiry)
        case .replaced:
            #expect(model.state().isLive)
            #expect(model.problem == .changedElsewhere)
        }
        #expect(model.link == nil, "the link \(link.count) characters long no longer opens, so it goes")
        #expect(model.notice == nil, "the notice about the dropped link goes with it")
    }

    @Test func aLetterEndedInThisSheetIsNotOpenedAgainByAnExpiryChange() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let shown = try ShownLink(try #require(model.link))
        await model.revoke()
        #expect(model.state() == .revoked)
        let stopped = harness.fake.shares.row(noteId: noteId.value)
        harness.fake.clearLog()
        await model.changeExpiry(to: .thirtyDays)
        #expect(harness.shareRequests.isEmpty)
        #expect(harness.fake.shares.row(noteId: noteId.value) == stopped)
        #expect(harness.fake.shares.fetchShared(token: shown.token.value, noteDeleted: { _ in false }) == nil)
    }

    // MARK: Values

    @Test(arguments: [0, 2, 3, 14, 29, 31, 60, -1, Int.max, Int.min])
    func aValueOutsideTheChoicesCannotBeBuiltSoCannotBeSent(_ days: Int) {
        // The change is built only from a `LetterExpiry`, and none exists for `days`.
        #expect(LetterExpiry(days: days) == nil)
    }

    @Test func everyChangeSentIsOneSevenOrThirtyDaysFromNowAndNothingElse() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let now = Date()
        let model = try harness.letterModel(noteId, now: { now })
        await model.load()
        await model.create()
        harness.fake.clearLog()
        for expiry in [LetterExpiry.oneDay, .thirtyDays, .sevenDays] {
            await model.changeExpiry(to: expiry)
            #expect(model.problem == nil)
        }
        let bodies = harness.shareWrites.compactMap(\.bodyObject)
        #expect(bodies.map { Array($0.keys) } == [["expires_at"], ["expires_at"], ["expires_at"]])
        #expect(bodies.compactMap { $0["expires_at"] as? String } == [1, 30, 7].map { VaultTime.isoString(now.addingTimeInterval(TimeInterval($0) * 86_400)) })
    }

    // MARK: Offline

    @Test func offlineTheControlIsDisabledAndATapSendsNothing() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        var offline = false
        let model = try harness.letterModel(noteId, isOffline: { offline })
        await model.load()
        await model.create()
        let before = harness.fake.shares.row(noteId: noteId.value)
        #expect(model.mayChangeExpiry)

        offline = true
        #expect(!model.mayChangeExpiry)
        harness.fake.clearLog()
        await model.changeExpiry(to: .oneDay)
        #expect(harness.shareRequests.isEmpty)
        #expect(model.expiryChangesStarted == 0)
        #expect(model.problem == .offline)
        #expect(model.expiry == .sevenDays, "the picker keeps the letter's expiry")
        #expect(harness.fake.shares.row(noteId: noteId.value) == before)
    }

    /// The network drops between the check and the reply: the request fails plainly,
    /// queues nothing, and the row shown stays as it was.
    @Test func aRequestThatCannotReachTheServerFailsPlainlyAndQueuesNothing() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let row = model.row
        let queued = harness.store.queueEntriesOrEmpty.count
        harness.fake.script(.failure(URLError(.notConnectedToInternet)), when: { $0.table == "note_shares" })
        await model.changeExpiry(to: .oneDay)
        #expect(model.problem == .offline)
        #expect(model.row == row)
        #expect(model.expiry == .sevenDays)
        #expect(model.link != nil)
        #expect(harness.store.queueEntriesOrEmpty.count == queued)
    }

    // MARK: Twice and late

    @Test func aDoubleTapSendsOneRequest() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        harness.fake.clearLog()
        // The first tap's request is held at the server, so the second tap comes while
        // it is in flight.
        let held = harness.fake.hold(when: { $0.table == "note_shares" && $0.method == "PATCH" })
        let first = Task { await model.changeExpiry(to: .oneDay) }
        await held.untilArrived()
        await model.changeExpiry(to: .thirtyDays)
        #expect(harness.shareRequests.count == 1)
        held.open()
        await first.value
        #expect(model.expiryChangesStarted == 1)
        #expect(harness.shareRequests.count == 1)
        #expect(model.expiry == .oneDay)
    }

    @Test func nothingElseRunsWhileTheChangeIsInFlight() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        harness.fake.clearLog()
        let held = harness.fake.hold(when: { $0.table == "note_shares" && $0.method == "PATCH" })
        let running = Task { await model.changeExpiry(to: .oneDay) }
        await held.untilArrived()
        #expect(model.phase == .changingExpiry)
        #expect(model.isBusy)
        await model.load()
        await model.create()
        await model.revoke()
        #expect(harness.shareRequests.count == 1)
        held.open()
        await running.value
        #expect(model.phase == .ready)
    }

    enum Ending: String, CaseIterable { case lock, signOut, closeSheet }

    @Test(arguments: Ending.allCases)
    func endingMidRequestAppliesNothingAndSendsNothingAfter(_ ending: Ending) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let held = harness.fake.hold(when: { $0.table == "note_shares" && $0.method == "PATCH" })
        let running = Task { await model.changeExpiry(to: .oneDay) }
        await held.untilArrived()
        switch ending {
        case .lock: harness.lock()
        case .signOut: harness.signOut()
        case .closeSheet: model.close()
        }
        #expect(model.isClosed)
        #expect(model.link == nil)
        #expect(model.row == nil)
        let count = harness.shareRequests.count
        held.open()
        await running.value
        #expect(model.isClosed, "the late reply is not applied")
        #expect(model.row == nil)
        #expect(model.link == nil)
        #expect(model.problem == nil)
        await model.changeExpiry(to: .thirtyDays)
        await model.load()
        #expect(harness.shareRequests.count == count, "no read-back and no request after the ending")
    }

    /// The server refuses the change. The read-back that follows is stale once the sheet
    /// closed, and sends nothing.
    @Test(arguments: Ending.allCases)
    func endingBeforeARefusalArrivesSendsNoReadBack(_ ending: Ending) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        end(.revoked, noteId, in: harness)
        let held = harness.fake.hold(when: { $0.table == "note_shares" && $0.method == "PATCH" })
        let running = Task { await model.changeExpiry(to: .oneDay) }
        await held.untilArrived()
        switch ending {
        case .lock: harness.lock()
        case .signOut: harness.signOut()
        case .closeSheet: model.close()
        }
        let count = harness.shareRequests.count
        held.open()
        await running.value
        #expect(harness.shareRequests.count == count)
        #expect(model.isClosed)
        #expect(model.problem == nil)
    }

    /// The ending comes while the read-back after a refusal is on its way: its reply is
    /// not shown.
    @Test(arguments: Ending.allCases)
    func endingDuringTheReadBackAppliesNothing(_ ending: Ending) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        end(.revoked, noteId, in: harness)
        let held = harness.fake.hold(when: { $0.table == "note_shares" && $0.method == "GET" })
        let running = Task { await model.changeExpiry(to: .oneDay) }
        await held.untilArrived()
        switch ending {
        case .lock: harness.lock()
        case .signOut: harness.signOut()
        case .closeSheet: model.close()
        }
        let count = harness.shareRequests.count
        held.open()
        await running.value
        #expect(harness.shareRequests.count == count)
        #expect(model.isClosed)
        #expect(model.row == nil)
        #expect(model.problem == nil)
    }

    // MARK: A new link whose outcome is unknown

    /// "Make a new link" lost its reply: the new letter may or may not be stored, and
    /// the sheet holds its key for the retry. No expiry change runs until the retry
    /// settles it, so the change can neither name the wrong token nor leave the key
    /// behind.
    enum LostCreate: String, CaseIterable { case replaceLanded, replaceDidNotLand }

    @Test(arguments: LostCreate.allCases)
    func noExpiryChangeWhileANewLinksOutcomeIsUnknown(_ kind: LostCreate) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let first = try ShownLink(try #require(model.link))

        switch kind {
        case .replaceLanded:
            harness.fake.shares.loseReplyAfterApplying(when: { $0.method == "PATCH" })
        case .replaceDidNotLand:
            harness.fake.script(.failure(URLError(.notConnectedToInternet)), when: { $0.table == "note_shares" && $0.method == "PATCH" })
        }
        await model.create()
        #expect(model.problem == .offline)
        #expect(model.holdsKey, "the new letter's key is kept for the retry")
        let stored = harness.fake.shares.row(noteId: noteId.value)
        #expect((stored?.token != first.token.value) == (kind == .replaceLanded))

        #expect(!model.mayChangeExpiry)
        harness.fake.clearLog()
        await model.changeExpiry(to: .oneDay)
        #expect(harness.shareRequests.isEmpty)
        #expect(model.expiryChangesStarted == 0)
        #expect(model.problem == .offline, "the retry message stands")
        #expect(harness.fake.shares.row(noteId: noteId.value) == stored)

        // The retry settles it; then the expiry can change, on the new letter.
        await model.create()
        let second = try ShownLink(try #require(model.link))
        #expect(second.token != first.token)
        #expect(!model.holdsKey)
        #expect(model.mayChangeExpiry)
        await model.changeExpiry(to: .oneDay)
        #expect(model.problem == nil)
        #expect(harness.fake.shares.row(noteId: noteId.value)?.token == second.token.value)
        #expect(model.link.map { try? ShownLink($0).token } == second.token)
    }

    // MARK: The link and the note

    @Test func theLinkIsTheSameByteForByteAndStillOpensTheSameLetter() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        model.includesTitle = true
        await model.create()
        let before = try #require(model.link)
        let stored = try #require(harness.fake.shares.row(noteId: noteId.value))
        await model.changeExpiry(to: .oneDay)
        let after = try #require(model.link)
        #expect(Data(before.utf8) == Data(after.utf8))
        let row = try #require(harness.fake.shares.row(noteId: noteId.value))
        #expect(row.id == stored.id && row.token == stored.token && row.payload == stored.payload && row.iv == stored.iv && row.version == stored.version)
        #expect(row.revokedAt == nil)
        #expect(row.expiresAt != stored.expiresAt)
        let shown = try ShownLink(after)
        let opened = try #require(harness.fake.shares.fetchShared(token: shown.token.value, noteDeleted: { _ in false }))
        let letter = try LetterCipher.decrypt(EncryptedLetter(ciphertext: opened.payload, iv: opened.iv, version: opened.version), token: shown.token, key: shown.key)
        #expect(letter.title == LetterKit.title)
        #expect(letter.content == LetterKit.html)
    }

    @Test func aChangeOfExpiryIsNotAnEdit() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        await harness.session.settle()
        let local = try #require(harness.session.storedNote(noteId))
        let server = try #require(harness.fake.note(noteId.value))
        let queue = try harness.store.queueEntries()
        harness.fake.clearLog()

        await model.changeExpiry(to: .oneDay)
        await harness.session.settle()
        #expect(model.problem == nil)
        #expect(harness.session.storedNote(noteId) == local, "the stored note, its updated_at and content hash")
        #expect(harness.fake.note(noteId.value) == server, "the server's note row")
        #expect(try harness.store.queueEntries() == queue)
        // Only the separate min_ios_version check and the note_shares expiry update run; no note/tag writes.
        #expect(harness.fake.restRequests.allSatisfy { $0.table == "note_shares" || $0.table == "schema_version" }, "\(harness.fake.restRequests.map(\.table))")
        #expect(harness.shareRequests.count == 1, "one request, no re-seal and no upload")
    }

    // MARK: Notes that may not get a new letter

    /// Like Stop sharing (172-3, review finding 5), a change of expiry needs no note
    /// content. A note in the trash, in conflict or that will not open can still change
    /// its live letter's expiry; it still gets no new letter.
    enum Unshareable: String, CaseIterable { case trashed, conflicted, locked }

    @Test(arguments: Unshareable.allCases)
    func aNoteThatMayNotGetANewLetterCanStillChangeItsLiveLettersExpiry(_ kind: Unshareable) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let link = try await harness.liveLetter(noteId)
        let expected: LetterRefusal
        switch kind {
        case .trashed:
            try harness.sql("UPDATE notes SET deletedAt = 1 WHERE id = ?", [noteId.value])
            expected = .trashed
        case .conflicted:
            try harness.sql("UPDATE notes SET syncStatus = 'conflict' WHERE id = ?", [noteId.value])
            expected = .conflict
        case .locked:
            try harness.sql("UPDATE notes SET encryptedPayload = ? WHERE id = ?", [Data(repeating: 9, count: 48).base64EncodedString(), noteId.value])
            expected = .locked
        }
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.createRefusal == expected)
        #expect(model.mayChangeExpiry)
        harness.fake.clearLog()
        await model.changeExpiry(to: .oneDay)
        #expect(model.problem == nil)
        #expect(model.expiry == .oneDay)
        #expect(harness.shareWrites.map(\.method) == ["PATCH"])
        #expect(harness.fake.shares.row(noteId: noteId.value)?.token == (try ShownLink(link)).token.value)
        #expect(model.createsStarted == 0)
    }

    enum Unreadable: String, CaseIterable { case deleted, otherUsers }

    @Test(arguments: Unreadable.allCases)
    func aNoteThatIsGoneOrAnotherAccountsSendsNoChange(_ kind: Unreadable) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        switch kind {
        case .deleted: try harness.sql("DELETE FROM notes WHERE id = ?", [noteId.value])
        case .otherUsers: try harness.sql("UPDATE notes SET userId = ? WHERE id = ?", [Kit.otherUser.value, noteId.value])
        }
        #expect(model.notice == .created)
        harness.fake.clearLog()
        await model.changeExpiry(to: .oneDay)
        #expect(harness.shareRequests.isEmpty)
        #expect(model.phase == .refused(kind == .deleted ? .missing : .otherUser))
        #expect(model.notice == nil, "no notice about a link the sheet no longer shows")
    }

    // MARK: The clock

    @Test func aThirtyDayChangeRefusedByTheCapSaysSoAndChangesNothing() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let before = harness.fake.shares.row(noteId: noteId.value)
        // The phone's clock runs an hour ahead of the server's.
        harness.fake.shares.serverNow = { Date().addingTimeInterval(-3600) }
        harness.fake.clearLog()
        await model.changeExpiry(to: .thirtyDays)
        #expect(model.problem == .clockAheadExpiry)
        #expect(harness.shareRequests.map(\.method) == ["PATCH", "GET"], "no automatic retry")
        #expect(harness.fake.shares.row(noteId: noteId.value) == before)
        #expect(model.expiry == .sevenDays, "the picker goes back to the letter's expiry")
        #expect(model.link != nil, "the letter is still live, so its link stays")
    }

    @Test func aServerRowFromAnotherUserIsNotChanged() async throws {
        // Row-level security: the update matches only the caller's rows.
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        harness.fake.shares.change(noteId: noteId.value) { $0.userId = Kit.otherUser.value }
        let theirs = harness.fake.shares.row(noteId: noteId.value)
        await model.changeExpiry(to: .oneDay)
        #expect(harness.fake.shares.row(noteId: noteId.value) == theirs)
        #expect(model.row == nil, "the caller cannot read it either")
        #expect(model.problem == .couldNotChangeExpiry)
    }
}
