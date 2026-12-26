import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 172-3: letters, where they should fire. The request lists are the web's, pinned.

@MainActor
@Suite("Letters: create, copy, revoke, re-share", .serialized)
struct LetterSharingTests {
    /// Request lines with the ids and tokens named.
    private func lines(_ harness: HostHarness, _ names: [String: String]) -> [String] {
        harness.shareRequests.map { $0.line(names) }
    }

    private func names(_ harness: HostHarness, _ noteId: LowercaseUUID, tokens: [String: String] = [:]) -> [String: String] {
        var names = [noteId.value: "N"]
        for row in harness.fake.shares.rows { names[row.id] = "R" }
        for (token, name) in tokens { names[token] = name }
        return names
    }

    // MARK: Request lists

    @Test func createSendsTheWebsRequests() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        harness.fake.clearLog()
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.state() == .none)
        await model.create()
        let shown = try ShownLink(try #require(model.link))
        #expect(harness.fake.violations.isEmpty, "\(harness.fake.violations)")
        #expect(lines(harness, names(harness, noteId, tokens: [shown.token.value: "T"])) == [
            "GET note_shares?select=*&note_id=eq.N",
            "POST note_shares?select=* Prefer:return=representation Accept:object {encrypted_payload,encryption_version,expires_at,iv,note_id,share_token}",
            "GET note_shares?select=*&note_id=eq.N",
        ])
        let insert = try #require(harness.shareWrites.first?.bodyObject)
        #expect(insert["user_id"] == nil, "the session names the user")
        #expect(insert["encryption_version"] as? Int == 1)
        #expect(model.notice == .created)
        #expect(model.state().isLive)
    }

    /// A note tagged on this device waits for the tag to sync, then may be shared.
    @Test func aNoteTaggedHereCanBeSharedOnceTheTagSynced() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        await harness.goOffline()
        let actions = harness.actions()
        let tag = try actions.createTag(named: "Fake journal").get()
        #expect(actions.toggleTag(tag.id, onNote: noteId))
        #expect(try harness.store.letterSource(noteId: noteId, keys: Kit.key(), keysUserId: Kit.testUser).refusal == .notSynced)

        harness.reachability.report(true)
        await harness.until { harness.session.isSyncing }
        await harness.session.settle()

        #expect(harness.queue.isEmpty)
        let read = try harness.store.letterSource(noteId: noteId, keys: Kit.key(), keysUserId: Kit.testUser)
        guard case .ready(let source) = read else {
            Issue.record("Expected a source, got \(read)")
            return
        }
        #expect(source.tags.map(\.name) == ["Fake journal"])
    }

    @Test func reshareReplacesTheRowWithTheWebsRequests() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let first = try ShownLink(try #require(model.link))
        harness.fake.clearLog()
        await model.create()
        let second = try ShownLink(try #require(model.link))
        #expect(lines(harness, names(harness, noteId, tokens: [first.token.value: "T1", second.token.value: "T2"])) == [
            "PATCH note_shares?id=eq.R&share_token=eq.T1&select=* Prefer:return=representation Accept:object {encrypted_payload,encryption_version,expires_at,iv,revoked_at,share_token}",
            "GET note_shares?select=*&note_id=eq.N",
        ])
        let patch = try #require(harness.shareWrites.first?.bodyObject)
        #expect(patch["revoked_at"] is NSNull)
        #expect(patch["note_id"] == nil)
        #expect(model.notice == .replaced)
        #expect(first.token != second.token)
        #expect(try first.key.fragmentText() != second.fragment)
    }

    @Test func revokeSendsTheWebsRequestNamingTheToken() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let shown = try ShownLink(try #require(model.link))
        harness.fake.clearLog()
        await model.revoke()
        #expect(lines(harness, names(harness, noteId, tokens: [shown.token.value: "T"])) == [
            "PATCH note_shares?note_id=eq.N&revoked_at=is.null&share_token=eq.T {revoked_at}",
            "GET note_shares?select=*&note_id=eq.N",
        ])
        #expect(model.state() == .revoked)
        #expect(model.notice == .stopped)
        #expect(model.link == nil)
        #expect(harness.fake.shares.fetchShared(token: shown.token.value, noteDeleted: { _ in false }) == nil)
    }

    // MARK: Re-share over every kind of row

    enum Existing: String, CaseIterable { case live, revoked, expired }

    @Test(arguments: Existing.allCases)
    func sharingANoteWithARowReplacesItAndTheOldLinkStops(_ existing: Existing) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        await model.create()
        let old = try ShownLink(try #require(model.link))
        switch existing {
        case .live: break
        case .revoked: await model.revoke()
        case .expired:
            harness.fake.shares.change(noteId: noteId.value) { $0.expiresAt = "2026-01-01T00:00:00.000Z" }
            model.close()
        }
        let again = model.isClosed ? try harness.letterModel(noteId) : model
        await again.load()
        switch existing {
        case .live: #expect(again.state().isLive)
        case .revoked: #expect(again.state() == .revoked)
        case .expired: #expect(again.state() == .expired(Date(timeIntervalSince1970: 1_767_225_600)))
        }
        await again.create()
        let new = try ShownLink(try #require(again.link))

        let rows = harness.fake.shares.rows
        #expect(rows.count == 1, "one row per note")
        let row = try #require(rows.first)
        #expect(row.token == new.token.value)
        #expect(row.revokedAt == nil)
        #expect(row.token != old.token.value)
        // The old token no longer finds anything; the new one opens with the new key only.
        #expect(harness.fake.shares.fetchShared(token: old.token.value, noteDeleted: { _ in false }) == nil)
        let fetched = try #require(harness.fake.shares.fetchShared(token: new.token.value, noteDeleted: { _ in false }))
        let sealed = EncryptedLetter(ciphertext: fetched.payload, iv: fetched.iv, version: fetched.version)
        #expect(try LetterCipher.decrypt(sealed, token: new.token, key: new.key).title == LetterKit.title)
        #expect(throws: LetterCipher.Failure.didNotDecrypt) { try LetterCipher.decrypt(sealed, token: new.token, key: old.key) }
    }

    // MARK: What the letter holds

    @Test func theStoredLetterOpensWithTheLinksKeyAndTokenOnly() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        model.includesTitle = true
        await model.create()
        let link = try #require(model.link)
        #expect(link.hasPrefix("https://letters.example.test/s/"))
        #expect(link.contains("/fake-letter-title#k="))
        let shown = try ShownLink(link)
        #expect(shown.fragment.utf8.count == 43)
        let row = try #require(harness.fake.shares.row(noteId: noteId.value))
        let payload = try LetterCipher.decrypt(row.sealed, token: shown.token, key: shown.key)

        // The note as stored, byte for byte, with its tags.
        #expect(payload.title == LetterKit.title)
        #expect(Array(payload.content.utf8) == Array(LetterKit.html.utf8))
        #expect(payload.tags == [LetterTag(name: "letters", color: "plum"), LetterTag(name: "quiet", color: "sage")])
        #expect(ServerTimestamp.milliseconds(payload.sharedAt) != nil)

        // Another token's AAD does not open it: the note-swap check.
        let other = try #require(LetterToken("AAAAAAAAAAAAAAAAAAAAAA"))
        #expect(throws: LetterCipher.Failure.didNotDecrypt) { try LetterCipher.decrypt(row.sealed, token: other, key: shown.key) }
        // The shown link's key is wiped in the model; the parsed copy is the only one.
        #expect(!model.holdsKey)
    }

    @Test func eachShareUsesAFreshKeyAndToken() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let model = try harness.letterModel(noteId)
        await model.load()
        var fragments: Set<String> = [], tokens: Set<String> = [], ivs: Set<String> = []
        for _ in 0..<5 {
            await model.create()
            let shown = try ShownLink(try #require(model.link))
            fragments.insert(shown.fragment)
            tokens.insert(shown.token.value)
            ivs.insert(try #require(harness.fake.shares.row(noteId: noteId.value)).iv)
        }
        #expect(fragments.count == 5 && tokens.count == 5 && ivs.count == 5)
    }

    @Test func aRefusedNoteLoadsOnceItSyncs() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        try harness.sql("UPDATE notes SET confirmedContentHash = NULL WHERE id = ?", [noteId.value])
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.createRefusal == .notSynced)
        try harness.sql("UPDATE notes SET confirmedContentHash = contentHash WHERE id = ?", [noteId.value])
        await model.sourceChanged()
        #expect(model.phase == .ready)
        #expect(model.createRefusal == nil)
    }

    /// Review finding 4 (PR #354): the share control shows only with a gateway and a
    /// valid letter host. `SyncedNotes.sharesLetters` reads this.
    @Test func theShareControlNeedsAGatewayAndAValidHost() async throws {
        let harness = try await HostHarness()
        _ = try await harness.syncedNoteWithTags()
        let session = harness.session
        #expect(session.letterEntry(infoDictionary: [LetterOrigin.hostKey: "letters.example.test"])?.origin.value == "https://letters.example.test")
        for bad: Any? in [nil, "", "$(YIDHAN_LETTER_HOST)", "http://letters.example.test", "localhost", 7] {
            let info: [String: Any]? = bad.map { [LetterOrigin.hostKey: $0] }
            #expect(session.letterEntry(infoDictionary: info) == nil, "\(String(describing: bad))")
        }
        #expect(session.letterEntry(infoDictionary: nil) == nil)
        harness.lock()
        #expect(session.letterEntry(infoDictionary: [LetterOrigin.hostKey: "letters.example.test"]) == nil, "a closed session has no control")
    }

    @Test func reopeningOnALiveLetterSelectsTheWebsExpiry() async throws {
        let now = Date()
        #expect(LetterExpiry.covering(now.addingTimeInterval(3600), now: now) == .oneDay)
        #expect(LetterExpiry.covering(now.addingTimeInterval(86_400 * 3), now: now) == .sevenDays)
        #expect(LetterExpiry.covering(now.addingTimeInterval(86_400 * 20), now: now) == .thirtyDays)
    }

    @Test func theOriginComesFromABareHost() {
        #expect(LetterOrigin(host: "yidhan.vercel.app")?.value == "https://yidhan.vercel.app")
        #expect(LetterOrigin(host: "Example.TEST")?.value == "https://example.test")
        for bad in [nil, "", "$(YIDHAN_LETTER_HOST)", "https://x.test", "x.test/", "localhost", ".x.test", "x.test."] {
            #expect(LetterOrigin(host: bad) == nil, "\(bad ?? "nil")")
        }
    }
}
