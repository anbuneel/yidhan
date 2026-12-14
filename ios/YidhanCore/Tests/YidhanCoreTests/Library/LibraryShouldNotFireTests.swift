import Foundation
import Testing
@testable import YidhanCore

// 166-2: the library. The cases where something should NOT happen come first.

@MainActor
@Suite("Library: where it should not fire")
struct LibraryShouldNotFireTests {
    // MARK: Late pulls are dropped (the epoch rule)

    @Test func aPullThatReturnsAfterALockIsDropped() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        let gate = Gate()
        harness.puller.hold(pull: 1, at: gate)
        await harness.signInAndUnlock("migrated")

        let loading = Task { await harness.session.loadLibrary() }
        await gate.untilArrived()
        harness.session.lock()
        await gate.open()
        await loading.value

        #expect(harness.session.library.state.isIdle)
        #expect(harness.session.library.notes.isEmpty)
        #expect(harness.session.screen == .locked)
    }

    @Test func aPullThatReturnsAfterASignOutIsDropped() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        let gate = Gate()
        harness.puller.hold(pull: 1, at: gate)
        await harness.signInAndUnlock("migrated")

        let loading = Task { await harness.session.loadLibrary() }
        await gate.untilArrived()
        await harness.session.signOut()
        await gate.open()
        await loading.value

        #expect(harness.session.library.state.isIdle)
        #expect(harness.session.screen == .signIn)
    }

    @Test func aPullThatReturnsAfterASignInAsAnotherUserShowsNoneOfTheFirstUsersNotes() async {
        // The other vector user cannot unlock with any passphrase the vectors hold, so
        // the second user stops on the unlock screen. That is where a late pull would
        // do harm: behind the unlock screen, holding the first user's notes.
        let harness = SessionHarness(accounts: ["migrated", "migrated-other-user"])
        harness.puller.rows(harness.twoNotes("migrated"))
        let gate = Gate()
        harness.puller.hold(pull: 1, at: gate)
        await harness.signInAndUnlock("migrated")

        let loading = Task { await harness.session.loadLibrary() }
        await gate.untilArrived()
        await harness.session.signOut()
        await harness.signIn("migrated-other-user")
        #expect(harness.session.screen == .locked)
        #expect(harness.session.user?.id == uuid("0a0b0c0d-1111-4222-8333-44445555ffff"))
        await gate.open()
        await loading.value

        #expect(harness.session.library.state.isIdle, "the first user's pull lands nowhere")
        #expect(harness.session.library.notes.isEmpty)
        #expect(harness.puller.pulledFor == [harness.userId("migrated")])
    }

    @Test func aPullThatReturnsAfterAnAutoLockIsDropped() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        let gate = Gate()
        harness.puller.hold(pull: 1, at: gate)
        await harness.signInAndUnlock("migrated")

        let loading = Task { await harness.session.loadLibrary() }
        await gate.untilArrived()
        harness.session.sceneDidChange(to: .background)
        harness.clock.advance(by: AppSession.defaultAutoLockAfter)
        harness.session.sceneDidChange(to: .active)
        await gate.open()
        await loading.value

        #expect(harness.session.screen == .locked)
        #expect(harness.session.library.state.isIdle)
    }

    // MARK: Leaving .unlocked clears every decrypted note

    @Test(arguments: ["lock", "auto-lock", "sign-out"])
    func leavingUnlockedClearsTheLibrary(way: String) async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(harness.session.library.notes.count == 2)

        switch way {
        case "lock":
            harness.session.lock()
        case "auto-lock":
            harness.session.sceneDidChange(to: .inactive)
            harness.session.sceneDidChange(to: .background)
            harness.clock.advance(by: AppSession.defaultAutoLockAfter + .seconds(1))
            harness.session.sceneDidChange(to: .inactive)
            harness.session.sceneDidChange(to: .active)
        default:
            await harness.session.signOut()
        }

        #expect(harness.session.screen != .unlocked)
        #expect(harness.session.library.state.isIdle)
        #expect(harness.session.library.notes.isEmpty)
        #expect(harness.session.library.noteForReading(uuid(LibraryRows.ids[0])) == nil)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func loadingWhileLockedDoesNothing() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signIn("migrated")
        await harness.session.loadLibrary()
        #expect(harness.puller.pullCount == 0)
        #expect(harness.session.library.state.isIdle)
    }

    // MARK: Encrypted reads fail closed

    @Test func onePlaintextRowAmongEncryptedRowsFailsTheWholeRead() async {
        let harness = SessionHarness(accounts: ["migrated"])
        var rows = harness.twoNotes("migrated")
        rows.notes.insert(LibraryRows.plaintext(id: LibraryRows.ids[2], userId: harness.userId("migrated")), at: 1)
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        #expect(harness.session.library.state == .failed(.unsafeData))
        #expect(harness.session.library.notes.isEmpty)
    }

    @Test func aPlaintextRowInTheTrashStillFailsTheWholeRead() async {
        let harness = SessionHarness(accounts: ["migrated"])
        var rows = harness.twoNotes("migrated")
        rows.notes.append(LibraryRows.plaintext(id: LibraryRows.ids[2], userId: harness.userId("migrated"), deletedAt: "2026-12-10T00:00:00+00:00"))
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        #expect(harness.session.library.state == .failed(.unsafeData))
    }

    @Test func aPlaintextRowOnRefreshDropsTheListLoadedBefore() async {
        let harness = SessionHarness(accounts: ["migrated"])
        var bad = harness.twoNotes("migrated")
        bad.notes.append(LibraryRows.plaintext(id: LibraryRows.ids[2], userId: harness.userId("migrated")))
        harness.puller.then(.success(harness.twoNotes("migrated")), .success(bad))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(harness.session.library.notes.count == 2)

        await harness.session.loadLibrary()

        #expect(harness.session.library.state == .failed(.unsafeData))
        #expect(harness.session.library.notes.isEmpty)
    }

    @Test func aRowWhoseCiphertextDoesNotOpenIsALockedCardAndTheRestStillShow() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        var rows = harness.twoNotes("migrated")
        rows.notes.append(LibraryRows.corrupted(id: LibraryRows.ids[2], keys: harness.keys("migrated"), userId: harness.userId("migrated")))
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        let notes = harness.session.library.notes
        #expect(notes.count == 3)
        let locked = try #require(notes.first { $0.id == uuid(LibraryRows.ids[2]) })
        #expect(locked.decryptionFailed)
        #expect(locked.title.isEmpty && locked.content.isEmpty && locked.preview == nil)
        #expect(harness.session.library.noteForReading(locked.id) == nil, "the reader cannot be reached for it")
        #expect(notes.filter { !$0.decryptionFailed }.map(\.title).sorted() == ["First fake note", "Second fake note"])
        #expect(harness.session.library.noteForReading(uuid(LibraryRows.ids[0]))?.title == "First fake note")
    }

    @Test func aRowForAnotherUserIdIsNotDecrypted() async throws {
        // Sealed correctly for this user, so it would open; but the row says it belongs
        // to someone else. It must stay closed.
        let harness = SessionHarness(accounts: ["migrated"])
        let keys = harness.keys("migrated")
        let userId = harness.userId("migrated")
        let foreign = LibraryRows.encrypted(
            id: LibraryRows.ids[2], title: "Not yours", content: "<p>Not yours</p>",
            keys: keys, userId: userId, storedUserId: "b0000000-0000-4000-8000-00000000000b"
        )
        var rows = harness.twoNotes("migrated")
        rows.notes.append(foreign)
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        let note = try #require(harness.session.library.notes.first { $0.id == uuid(LibraryRows.ids[2]) })
        #expect(note.decryptionFailed)
        #expect(note.title.isEmpty && note.content.isEmpty)
        #expect(harness.session.library.noteForReading(note.id) == nil)
    }

    @Test func aRowForAnotherUserThatIsPlaintextStillFailsTheRead() async {
        let harness = SessionHarness(accounts: ["migrated"])
        var rows = harness.twoNotes("migrated")
        rows.notes.append(LibraryRows.plaintext(id: LibraryRows.ids[2], userId: uuid("b0000000-0000-4000-8000-00000000000b")))
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .failed(.unsafeData))
    }

    @Test func aRowWithAMismatchedAADIsLocked() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let swapped = LibraryRows.encrypted(
            id: LibraryRows.ids[2], title: "Swapped", content: "<p>Swapped</p>",
            keys: harness.keys("migrated"), userId: harness.userId("migrated"), aadNoteId: LibraryRows.ids[3]
        )
        var rows = harness.twoNotes("migrated")
        rows.notes.append(swapped)
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        let note = try #require(harness.session.library.notes.first { $0.id == uuid(LibraryRows.ids[2]) })
        #expect(note.decryptionFailed)
        #expect(harness.session.library.notes.filter { !$0.decryptionFailed }.count == 2)
    }

    @Test func aRowWhoseIdIsNotAUUIDFailsTheRead() async {
        let harness = SessionHarness(accounts: ["migrated"])
        var rows = harness.twoNotes("migrated")
        rows.notes[0].id = "not-a-uuid"
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .failed(.unsafeData))
    }

    // MARK: Trash and links

    @Test func aNoteInTheTrashDoesNotAppear() async {
        let harness = SessionHarness(accounts: ["migrated"])
        var rows = harness.twoNotes("migrated")
        rows.notes.append(LibraryRows.encrypted(
            id: LibraryRows.ids[2], title: "Faded fake note", content: "<p>In the trash</p>",
            keys: harness.keys("migrated"), userId: harness.userId("migrated"),
            deletedAt: "2026-10-01T00:00:00+00:00"
        ))
        harness.puller.rows(rows)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        #expect(harness.session.library.notes.map(\.title).sorted() == ["First fake note", "Second fake note"])
        #expect(harness.session.library.noteForReading(uuid(LibraryRows.ids[2])) == nil)
    }

    @Test func aJavascriptLinkOpensNothingFromTheLibraryPath() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let content = #"<p>Click <a href="javascript:alert(1)">here</a> or <a href="https://example.com">there</a>.</p>"#
        harness.puller.rows(PulledRows(notes: [
            LibraryRows.encrypted(id: LibraryRows.ids[0], title: "Links", content: content, keys: harness.keys("migrated"), userId: harness.userId("migrated")),
        ]))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        let note = try #require(harness.session.library.noteForReading(uuid(LibraryRows.ids[0])))
        let document = try NoteHTMLParser.parse(note.content)
        guard case .paragraph(let paragraph) = document.blocks.first else {
            Issue.record("expected a paragraph")
            return
        }
        let runs = InlineRun.runs(for: paragraph.content)
        let links = runs.map { InlineStyle(marks: $0.marks).link }
        #expect(runs.first { $0.text == "here" }.map { InlineStyle(marks: $0.marks).link } == .some(nil), "the javascript: link opens nothing")
        #expect(links.compactMap { $0 } == [URL(string: "https://example.com")!])
    }

    // MARK: The privacy cover

    @Test func thePrivacyCoverIsUpWhenNotActiveAndNeitherLocksNorClears() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()

        for phase in [AppPhase.inactive, .background, .inactive, .active] {
            harness.session.sceneDidChange(to: phase)
            #expect(PrivacyCover.isShown(in: phase) == (phase != .active))
            #expect(harness.session.screen == .unlocked)
            #expect(harness.session.library.notes.count == 2)
            #expect(harness.session.keyHolder.keys != nil)
        }
        #expect(PrivacyCover.isShown(in: .inactive))
        #expect(PrivacyCover.isShown(in: .background))
        #expect(!PrivacyCover.isShown(in: .active))
    }

    // MARK: Empty, offline and server errors

    @Test func anEmptyAccountShowsTheEmptyStateNotAnError() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .loaded(notes: [], refreshFailure: nil))
    }

    @Test func anAccountWithOnlyTrashedNotesShowsTheEmptyState() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.rows(PulledRows(notes: [
            LibraryRows.encrypted(id: LibraryRows.ids[0], title: "Faded", content: "<p>x</p>", keys: harness.keys("migrated"), userId: harness.userId("migrated"), deletedAt: "2026-12-01T00:00:00+00:00"),
        ]))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .loaded(notes: [], refreshFailure: nil))
    }

    @Test func offlineAndServerFailuresShowTheErrorStateAndRetryWorks() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.then(.failure(AuthGatewayError.network), .failure(AuthGatewayError.server(message: "")))
        harness.puller.rows(harness.twoNotes("migrated"))
        await harness.signInAndUnlock("migrated")

        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .failed(.offline))
        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .failed(.server))
        await harness.session.loadLibrary()
        #expect(harness.session.library.notes.count == 2)
    }

    @Test func aFailedRefreshKeepsTheLastWholeListAndSaysSo() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.then(.success(harness.twoNotes("migrated")), .failure(AuthGatewayError.server(message: "")))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        await harness.session.loadLibrary()

        guard case .loaded(let notes, let failure) = harness.session.library.state else {
            Issue.record("expected the list to stay")
            return
        }
        #expect(notes.count == 2)
        #expect(failure == .server)
        #expect(!harness.session.library.isRefreshing)
    }

    @Test func aRefusedSessionDuringAPullSignsOutAndClears() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.then(.success(harness.twoNotes("migrated")), .failure(AuthGatewayError.sessionRejected))
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        await harness.session.loadLibrary()

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.library.state.isIdle)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func anAccountChangeDuringAPullShowsNothing() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.puller.fail(VaultProcedureError.accountChanged)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .failed(.server))
        #expect(harness.session.library.notes.isEmpty)
    }

    @Test func aDecryptAfterTheKeyIsWipedOpensNothing() throws {
        // A lock wipes the key while a pull is decrypting. Whatever it decrypts after
        // that comes out locked, before the epoch check even drops it.
        let keys = Fixtures.web.vault.account("migrated").masterKey
        let userId = uuid(Fixtures.web.vault.account("migrated").userId)
        let rows = PulledRows(notes: [
            LibraryRows.encrypted(id: LibraryRows.ids[0], title: "Fake", content: "<p>Fake</p>", keys: keys, userId: userId),
        ])
        keys.wipe()
        let notes = try LibraryBuilder.build(rows, keys: keys, userId: userId)
        #expect(notes.map(\.decryptionFailed) == [true])
        #expect(notes.map(\.title) == [""])
    }
}

/// The library's own guard, apart from the session's epoch: either one alone drops a
/// late load, so each is tested by itself.
@MainActor
@Suite("Library: its own generation guard")
struct LibraryGenerationTests {
    static let note = LibraryNote(
        id: uuid(LibraryRows.ids[0]), title: "Fake", content: "<p>Fake</p>", decryptionFailed: false,
        pinned: false, createdAt: nil, updatedAt: nil, tags: [], preview: NotePreview(title: "Fake", preview: "")
    )

    @Test func aLoadThatFinishesAfterAClearIsDropped() {
        let library = Library()
        let generation = library.beginLoad()
        #expect(library.state == .loading)
        library.clear()
        library.finishLoad(generation, with: .success([Self.note]))
        #expect(library.state == .idle)
        #expect(library.notes.isEmpty)
    }

    @Test func anOlderLoadCannotReplaceANewerOne() {
        let library = Library()
        let older = library.beginLoad()
        let newer = library.beginLoad()
        library.finishLoad(newer, with: .success([]))
        library.finishLoad(older, with: .success([Self.note]))
        #expect(library.state == .loaded(notes: [], refreshFailure: nil))
    }

    @Test func aRefreshKeepsTheListOnScreenWhileItRuns() {
        let library = Library()
        library.finishLoad(library.beginLoad(), with: .success([Self.note]))
        _ = library.beginLoad()
        #expect(library.isRefreshing)
        #expect(library.notes.count == 1)
    }
}
