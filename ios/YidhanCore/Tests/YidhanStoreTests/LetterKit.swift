import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Shared by the 172-3 letter tests: the real `LetterSheetModel`, the real store's
// `letterSource`, and the real `SupabaseLetterServer` over `FakeWriteServer`'s
// `note_shares` table. Nothing reaches the network. Every id, title and word is made up.

enum LetterKit {
    static let origin = LetterOrigin(host: "letters.example.test")!
    static let html = "<h2>Fake heading</h2><p>Fake <strong>bold</strong> and <em>italic</em> words &amp; a slash /.</p><ul><li><p>Fake item</p></li></ul>"
    static let title = "Fake letter title"
}

@MainActor
extension HostHarness {
    /// A synced note with two tags, put on the server before the unlock and pulled by it.
    func syncedNoteWithTags(title: String = LetterKit.title, html: String = LetterKit.html) async throws -> LowercaseUUID {
        let id = try serverNote(title: title, html: html)
        let stamp = fake.nextStamp()
        let quiet = SyncKit.id(), letters = SyncKit.id()
        fake.putTag(FakeWriteServer.TagRow(userId: Kit.testUser.value, id: quiet, name: "quiet", color: "sage", createdAt: stamp, updatedAt: stamp))
        fake.putTag(FakeWriteServer.TagRow(userId: Kit.testUser.value, id: letters, name: "letters", color: "plum", createdAt: stamp, updatedAt: stamp))
        fake.putLink(.init(userId: Kit.testUser.value, noteId: id, tagId: quiet))
        fake.putLink(.init(userId: Kit.testUser.value, noteId: id, tagId: letters))
        await unlockAndSettle()
        let noteId = LowercaseUUID(id)!
        #expect(session.storedNote(noteId)?.syncStatus == "synced")
        return noteId
    }

    /// The sheet's model, wired as `SyncedNotes.letterSheet` wires it. `editor` is the
    /// open note screen's store; by default the note is opened now, as the screen would.
    func letterModel(
        _ noteId: LowercaseUUID,
        now: @escaping () -> Date = Date.init,
        unsavedWords: @escaping @MainActor () -> Bool = { false },
        editor: EditorNoteStore? = nil,
        isOffline: @escaping @MainActor () -> Bool = { false },
        makeLetter: ((LetterPayload) throws -> NewLetter)? = nil
    ) throws -> LetterSheetModel {
        let server = try #require(session.letterServer)
        let session = session, holder = holder
        let shown = editor ?? session.openNote(noteId, keys: Kit.key())?.store
        let source: @MainActor () -> LetterSourceRead = {
            session.letterSource(noteId, keys: holder.keys, keysUserId: holder.userId, editor: shown, editorHoldsUnsavedWords: unsavedWords())
        }
        if let makeLetter {
            return LetterSheetModel(
                noteId: noteId,
                server: server,
                origin: LetterKit.origin,
                source: source,
                keyHolder: holder,
                now: now,
                isOffline: isOffline,
                clientVersionGate: session.clientVersionGate,
                recheckClientVersion: { await session.refreshClientVersion() },
                makeLetter: makeLetter
            )
        }
        return LetterSheetModel(
            noteId: noteId,
            server: server,
            origin: LetterKit.origin,
            source: source,
            keyHolder: holder,
            now: now,
            isOffline: isOffline,
            clientVersionGate: session.clientVersionGate,
            recheckClientVersion: { await session.refreshClientVersion() }
        )
    }

    var shareRequests: [WriteRequest] { fake.restRequests.filter { $0.table == "note_shares" } }
    var shareWrites: [WriteRequest] { shareRequests.filter { $0.method != "GET" } }

    /// A live letter made through the sheet, then the sheet closed. Returns the link.
    func liveLetter(_ noteId: LowercaseUUID) async throws -> String {
        let model = try letterModel(noteId)
        await model.load()
        await model.create()
        let link = try #require(model.link)
        model.close()
        return link
    }

    /// Raw SQL into the session's store, as another state would leave it.
    func sql(_ statement: String, _ arguments: StatementArguments = []) throws {
        try store.queue.write { try $0.execute(sql: statement, arguments: arguments) }
    }
}

/// The parts of a shown link.
struct ShownLink {
    let token: LetterToken
    let key: LetterKey
    let fragment: String

    init(_ link: String) throws {
        let url = try #require(URL(string: link))
        let parsed = try #require(LetterLink.parse(url: url))
        token = parsed.token
        key = parsed.key
        fragment = try parsed.key.fragmentText()
    }
}

extension FakeShareTable.ShareRow {
    var sealed: EncryptedLetter { EncryptedLetter(ciphertext: payload, iv: iv, version: version) }
}
