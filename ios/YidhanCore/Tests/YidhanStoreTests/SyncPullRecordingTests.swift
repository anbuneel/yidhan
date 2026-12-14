import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The exact requests a pull sends (168-3), recorded by the fake server: a first pull,
// an incremental pull, the fall back to a full pull when a confirmed hash is missing,
// and a full sync. Every pull request is a GET. Ids are swapped for names.

@Suite("Sync pulls: recorded requests")
struct SyncPullRecordingTests {
    /// The data reads page on `(updated_at, id)`, keyed by the last row's raw server
    /// timestamp; the id scans page on `id`.
    static func firstPull(_ h: WriteHarness) -> [String] {
        [
            "GET notes?select=*&order=updated_at.asc%2Cid.asc&limit=2",
            "GET notes?select=*&\(key(h, noteB))&order=updated_at.asc%2Cid.asc&limit=2",
            "GET notes?select=id&order=id.asc&limit=2",
            "GET notes?select=id&id=gt.<b>&order=id.asc&limit=2",
            "GET tags?select=*&order=updated_at.asc%2Cid.asc&limit=2",
            "GET tags?select=id&order=id.asc&limit=2",
            "GET note_tags?select=note_id%2Ctag_id&order=note_id.asc%2Ctag_id.asc&limit=2",
        ]
    }

    /// The `or` page key after `noteId`, form-encoded, with the id shown by name.
    static func key(_ h: WriteHarness, _ noteId: String) -> String {
        let raw = h.fake.note(noteId)?.updatedAt ?? ""
        let value = "(updated_at.gt.\"\(raw)\",and(updated_at.eq.\"\(raw)\",id.gt.\(noteId)))"
        return "or=" + SupabaseNoteWriteServer.formEncode(value).replacingOccurrences(of: noteId, with: names[noteId] ?? noteId)
    }

    /// Ids sort as `a`, `b`, `c` on the server, so the pages are stable.
    static let noteA = "0a000000-0000-4000-8000-00000000000a"
    static let noteB = "0b000000-0000-4000-8000-00000000000b"
    static let noteC = "0c000000-0000-4000-8000-00000000000c"
    static let tag = "0d000000-0000-4000-8000-00000000000d"
    static let names = [noteA: "<a>", noteB: "<b>", noteC: "<c>", tag: "<tag>"]

    static func seeded() async throws -> WriteHarness {
        let h = try await WriteHarness.make()
        h.serverNote(id: noteA)
        h.serverNote(id: noteB)
        h.serverTag(id: tag)
        h.serverLink(noteA, tag)
        h.fake.clearLog()
        return h
    }

    @Test func aFirstPull() async throws {
        let h = try await Self.seeded()

        let result = try await h.pull(pageSize: 2)

        #expect(result.fullNotePull)
        #expect(result.pulledNotes == 2 && result.pulledTags == 1 && result.linksAdded == 1)
        #expect(h.fake.lines(Self.names) == Self.firstPull(h))
        #expect(h.fake.restRequests.allSatisfy { $0.method == "GET" })
    }

    @Test func anIncrementalPull() async throws {
        let h = try await Self.seeded()
        try await h.pull(pageSize: 2)
        let noteCursor = ServerTimestamp.isoString(milliseconds: try h.store.pullCursors().notes)
        let tagCursor = ServerTimestamp.isoString(milliseconds: try h.store.pullCursors().tags)
        h.serverNote(id: Self.noteC)
        h.fake.clearLog()

        let result = try await h.pull(pageSize: 2)

        #expect(!result.fullNotePull)
        #expect(result.pulledNotes == 1)
        let encode = { (text: String) in SupabaseNoteWriteServer.formEncode(text) }
        #expect(h.fake.lines(Self.names) == [
            // The cursor is in milliseconds and Postgres keeps microseconds, so the
            // newest row comes back too (<b>). It is skipped, not rewritten.
            "GET notes?select=*&updated_at=gt.\(encode(noteCursor))&order=updated_at.asc%2Cid.asc&limit=2",
            "GET notes?select=*&updated_at=gt.\(encode(noteCursor))&\(Self.key(h, Self.noteC))&order=updated_at.asc%2Cid.asc&limit=2",
            "GET notes?select=id&order=id.asc&limit=2",
            "GET notes?select=id&id=gt.<b>&order=id.asc&limit=2",
            "GET tags?select=*&updated_at=gt.\(encode(tagCursor))&order=updated_at.asc%2Cid.asc&limit=2",
            "GET tags?select=id&order=id.asc&limit=2",
            "GET note_tags?select=note_id%2Ctag_id&order=note_id.asc%2Ctag_id.asc&limit=2",
        ])
        #expect(h.fake.restRequests.allSatisfy { $0.method == "GET" })
    }

    /// A synced note with no confirmed hash: the notes read has no cursor.
    @Test func aFullPullFallback() async throws {
        let h = try await Self.seeded()
        try await h.pull(pageSize: 2)
        let tagCursor = ServerTimestamp.isoString(milliseconds: try h.store.pullCursors().tags)
        try h.setLocal(Self.noteA, "confirmedContentHash = NULL")
        h.fake.clearLog()

        let result = try await h.pull(pageSize: 2)

        #expect(result.fullNotePull)
        #expect(try h.local(Self.noteA).confirmedContentHash == h.fake.note(Self.noteA)?.contentHash)
        let encode = { (text: String) in SupabaseNoteWriteServer.formEncode(text) }
        var expected = Self.firstPull(h)
        expected[4] = "GET tags?select=*&updated_at=gt.\(encode(tagCursor))&order=updated_at.asc%2Cid.asc&limit=2"
        #expect(h.fake.lines(Self.names) == expected)
    }

    /// Pull, then push one new note: the pull's reads, then the create's check and insert.
    @Test func aFullSync() async throws {
        let h = try await Self.seeded()
        let local = try h.createNote()
        var names = Self.names
        names[local] = "<new>"

        let result = try await h.engine(pageSize: 2).fullSync()

        #expect(result.push?.processed == 1)
        #expect(h.fake.lines(names) == Self.firstPull(h) + [
            "GET notes?select=id%2Cupdated_at%2Ccontent_hash&id=eq.<new>",
            "POST notes?select=* Prefer:return=representation Accept:object {content,content_hash,created_at,display_updated_at,encrypted_payload,encryption_iv,encryption_version,id,pinned,title}",
        ])
    }
}
