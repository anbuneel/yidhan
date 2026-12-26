import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The exact requests realtime and a conflict resolve send (168-4), recorded by the fake
// server. Realtime note and tag events send nothing: the row came with the event. A link
// event sends one GET for that note's links. A resolve sends nothing; the next drain
// sends what it queued. Ids are swapped for names.

@Suite("Realtime and conflicts: recorded requests")
struct SyncRealtimeRecordingTests {
    static let noteA = "0a000000-0000-4000-8000-00000000000a"
    static let tagA = "0d000000-0000-4000-8000-00000000000d"

    @Test func noteAndTagEventsSendNothingAndALinkEventSendsOneRead() async throws {
        let h = try await WriteHarness.make()
        let note = h.serverNote(id: Self.noteA)
        let tag = h.serverTag(id: Self.tagA)
        h.serverLink(note, tag)
        let (engine, source, log) = try await h.realtimeEngine()
        h.fake.clearLog()

        source.send(try h.upsertEvent(note))
        source.send(try h.tagEvent(tag))
        await engine.settle()
        #expect(h.fake.restRequests.isEmpty)

        source.send(.noteTagsChanged(noteId: note))
        source.send(.tagDeleted(id: SyncKit.id()))
        source.send(.noteDeleted(id: SyncKit.id()))
        await engine.settle()
        #expect(log.outcomes == [.applied(.applied), .applied(.applied), .applied(.links(added: 1, removed: 0)), .applied(.notHeld), .applied(.notHeld)])
        #expect(h.fake.lines([note: "<a>", tag: "<tag>"]) == [
            "GET note_tags?select=note_id%2Ctag_id&note_id=eq.<a>&order=tag_id.asc&limit=1000",
        ])
        #expect(h.fake.violations.isEmpty)
    }

    @Test func aResolveSendsNothingAndTheNextDrainSendsOnlyWhatItQueued() async throws {
        let h = try await WriteHarness.make()
        let id = try await h.contentConflict()
        let losing = try #require(h.fake.note(id)).encryptedPayload
        let copy = NoteConflictCopy.copyId(sourceNoteId: LowercaseUUID(id)!, copiedCiphertext: losing).value
        let names = [id: "<note>", copy: "<copy>"]
        let engine = try h.engine()
        h.fake.clearLog()

        try await engine.resolveConflict(noteId: LowercaseUUID(id)!, choice: .local, expected: try h.token(id), keys: Kit.key(), keysUserId: Kit.testUser)
        #expect(h.fake.restRequests.isEmpty)

        let raw = try #require(h.fake.note(id)).updatedAt
        _ = try await engine.processQueue()
        // The update and the copy's create run in one batch, so their order varies.
        let lines = h.fake.lines(names)
        #expect(lines.count == 4)
        #expect(Set(lines) == [
            // The chosen version: the read before the write, then the write filtered on
            // the version that read returned. No conflict: the kept server version is
            // the one this device last saw.
            // `deleted_at` is always sent, so the server never keeps the other version's.
            "GET notes?select=*&id=eq.<note>",
            "PATCH notes?id=eq.<note>&updated_at=eq.\(SupabaseNoteWriteServer.formEncode(raw))&select=* Prefer:return=representation Accept:object {content,content_hash,deleted_at,encrypted_payload,encryption_iv,encryption_version,pinned,title}",
            // The copy of the other version: the existence check, then the insert.
            "GET notes?select=id%2Cupdated_at%2Ccontent_hash&id=eq.<copy>",
            "POST notes?select=* Prefer:return=representation Accept:object {content,content_hash,created_at,display_updated_at,encrypted_payload,encryption_iv,encryption_version,id,pinned,title}",
        ])
        #expect(h.fake.violations.isEmpty)
    }
}
