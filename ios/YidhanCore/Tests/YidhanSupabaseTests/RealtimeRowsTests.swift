import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 168-4: realtime rows, as the server sends them, mapped to events. No socket is opened.
// Every id and ciphertext is made up.

@Suite("Realtime rows")
struct RealtimeRowsTests {
    static let note = "0a0b0c0d-1111-4222-8333-0000000168c4"
    static let tag = "0a0b0c0d-1111-4222-8333-0000000168d4"
    static let user = "0a0b0c0d-1111-4222-8333-0000000168e4"

    static var noteRecord: [String: AnyJSON] {
        [
            "id": .string(note), "user_id": .string(user), "title": .string(""), "content": .string(""),
            "encrypted_payload": .string("ZmFrZQ=="), "encryption_iv": .string("aXY="), "encryption_version": .integer(1),
            "content_hash": .string("fakehash"), "pinned": .bool(true), "deleted_at": .null,
            "created_at": .string("2026-12-14T03:00:00.123456+00:00"), "updated_at": .string("2026-12-14T03:00:01.123456+00:00"),
            "display_updated_at": .string("2026-12-14T03:00:01.123456+00:00"),
        ]
    }

    @Test func aNoteInsertOrUpdateBecomesAnUpsertWithItsRawTimestamps() throws {
        let event = try #require(RealtimeRows.event(table: .notes, record: Self.noteRecord, oldRecord: [:], deleted: false))
        guard case .noteUpserted(let row) = event else {
            Issue.record("Expected an upsert, got \(event)")
            return
        }
        #expect(row.id == Self.note)
        #expect(row.userId == Self.user)
        #expect(row.updatedAt == "2026-12-14T03:00:01.123456+00:00")
        #expect(row.pinned == true)
        #expect(row.encryptionVersion == 1)
    }

    @Test func aNoteRowMissingAFieldStillReachesTheStoreWhichRefusesIt() {
        // The mapper does not judge: a row without its owner or a timestamp still maps,
        // so the store's checks, shared with pull, decide.
        var record = Self.noteRecord
        record["user_id"] = nil
        record["updated_at"] = nil
        guard case .noteUpserted(let row)? = RealtimeRows.event(table: .notes, record: record, oldRecord: [:], deleted: false) else {
            Issue.record("Expected an upsert")
            return
        }
        #expect(row.userId == nil)
        #expect(row.updatedAt == nil)
    }

    @Test func aRowThatCannotNameItsNoteOrTagIsDropped() {
        #expect(RealtimeRows.event(table: .notes, record: ["title": .string("")], oldRecord: [:], deleted: false) == nil)
        #expect(RealtimeRows.event(table: .notes, record: [:], oldRecord: [:], deleted: true) == nil)
        #expect(RealtimeRows.event(table: .tags, record: [:], oldRecord: ["name": .string("x")], deleted: true) == nil)
        #expect(RealtimeRows.event(table: .noteTags, record: [:], oldRecord: ["tag_id": .string(Self.tag)], deleted: true) == nil)
        // A delete reads the old record's id: one that is not a string names nothing.
        #expect(RealtimeRows.event(table: .notes, record: [:], oldRecord: ["id": .integer(4)], deleted: true) == nil)
        #expect(RealtimeRows.event(table: .tags, record: [:], oldRecord: ["id": .integer(4)], deleted: true) == nil)
    }

    @Test func deletesUseTheOldRecordsId() {
        #expect(RealtimeRows.event(table: .notes, record: [:], oldRecord: ["id": .string(Self.note)], deleted: true) == .noteDeleted(id: Self.note))
        #expect(RealtimeRows.event(table: .tags, record: [:], oldRecord: ["id": .string(Self.tag)], deleted: true) == .tagDeleted(id: Self.tag))
    }

    @Test func aTagUpsertCarriesItsOwner() throws {
        let record: [String: AnyJSON] = [
            "id": .string(Self.tag), "user_id": .string(Self.user), "name": .string("Fake"), "color": .string("gold"),
            "created_at": .string("2026-12-14T03:00:00+00:00"), "updated_at": .string("2026-12-14T03:00:00+00:00"),
        ]
        let event = try #require(RealtimeRows.event(table: .tags, record: record, oldRecord: [:], deleted: false))
        guard case .tagUpserted(let tag, let owner) = event else {
            Issue.record("Expected a tag upsert")
            return
        }
        #expect(tag.id == Self.tag)
        #expect(tag.name == "Fake")
        #expect(owner == Self.user)
    }

    @Test func anyLinkChangeNamesItsNoteForAReconcile() {
        let link: [String: AnyJSON] = ["note_id": .string(Self.note), "tag_id": .string(Self.tag)]
        #expect(RealtimeRows.event(table: .noteTags, record: link, oldRecord: [:], deleted: false) == .noteTagsChanged(noteId: Self.note))
        #expect(RealtimeRows.event(table: .noteTags, record: [:], oldRecord: link, deleted: true) == .noteTagsChanged(noteId: Self.note))
    }

    /// With the editing switch read as off.
    @Test func switchOffASourceIsNotBuiltForAnAccountThatMayNotEdit() throws {
        // A client whose every request goes to the recorder; none is sent here.
        let recorder = Recorder()
        let client = recorder.gateway().client
        let user = LowercaseUUID(Self.user)!
        #expect(throws: SyncFailure.writesNotAllowed) {
            try SupabaseRealtimeSource(client: client, gate: RequestGate(), userId: user, testAccount: TestAccountSetting.none.withSwitchOff)
        }
        #expect(throws: SyncFailure.writesNotAllowed) {
            try SupabaseRealtimeSource(client: client, gate: RequestGate(), userId: user, testAccount: TestAccountSetting(userId: LowercaseUUID(Self.note)).withSwitchOff)
        }
        #expect(try SupabaseRealtimeSource(client: client, gate: RequestGate(), userId: user, testAccount: TestAccountSetting(userId: user).withSwitchOff).userId == user)
        #expect(recorder.requests.isEmpty)
    }

    /// With the switch on, a real account gets a source, whatever the test-account
    /// setting says. Building it sends nothing.
    @Test func switchOnASourceIsBuiltForARealAccount() throws {
        let recorder = Recorder()
        let client = recorder.gateway().client
        let user = LowercaseUUID(Self.user)!
        for setting in [TestAccountSetting.none, TestAccountSetting(userId: LowercaseUUID(Self.note))] {
            #expect(try SupabaseRealtimeSource(client: client, gate: RequestGate(), userId: user, testAccount: setting).userId == user)
        }
        #expect(recorder.requests.isEmpty)
    }
}
