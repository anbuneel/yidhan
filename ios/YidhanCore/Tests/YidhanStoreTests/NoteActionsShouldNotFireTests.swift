import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 172-1: pin, tags, trash and delete, where they must NOT fire. Written before the cases
// where they should (CLAUDE.md, "Test where the feature should not fire").

@MainActor
@Suite("Pin, tags, trash: where they should not fire", .serialized)
struct NoteActionsShouldNotFireTests {
    // MARK: Another account

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test(arguments: [TestAccountSetting.none.withSwitchOff, TestAccountSetting(userId: Kit.otherUser).withSwitchOff])
    func switchOffAnotherAccountGetsNoActionsNoFileAndNoRequest(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.fake.clearLog()
        #expect(!harness.unlock())
        // No session, so nothing can build `NoteActions`: the library gets no control
        // that writes.
        #expect(harness.host.session == nil)
        #expect(harness.files().isEmpty)
        #expect(harness.fake.restRequests.isEmpty)
    }

    /// With the editing switch read as off.
    @Test func switchOffTheStoreRefusesEveryChangeForAnotherAccountEvenIfAUIBugAsked() throws {
        // The store opened past the permission check, as a UI bug could only wish to.
        let directory = Kit.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LocalNoteDatabase.openWithoutPermissionCheck(userId: Kit.testUser, testAccount: TestAccountSetting.none.withSwitchOff, directory: directory)
        let note = LowercaseUUID(UUID())
        let tag = LowercaseUUID(UUID())
        let attempts: [() throws -> Void] = [
            { _ = try store.setPinned(noteId: note, pinned: true, at: Kit.now) },
            { _ = try store.moveToTrash(noteId: note, at: Kit.now) },
            { _ = try store.restoreFromTrash(noteId: note, at: Kit.now) },
            { _ = try store.deletePermanently(noteId: note, at: Kit.now) },
            { _ = try store.deletePermanently(noteIds: [note], at: Kit.now) },
            { _ = try store.createTag(name: "Fake", at: Kit.now) },
            { _ = try store.renameTag(tagId: tag, to: "Fake", at: Kit.now) },
            { _ = try store.deleteTag(tagId: tag, at: Kit.now) },
            { _ = try store.addTag(tagId: tag, toNote: note, at: Kit.now) },
            { _ = try store.removeTag(tagId: tag, fromNote: note, at: Kit.now) },
        ]
        for attempt in attempts {
            #expect(throws: LocalNoteDatabase.Failure.editingNotAllowed) { try attempt() }
        }
        #expect(try store.counts().queue == 0)
    }

    // MARK: A locked note

    @Test func aLockedNoteCannotBePinnedTaggedOrTrashedFromTheLibraryAndKeepsItsCiphertext() async throws {
        let harness = try await HostHarness()
        let id = SyncKit.id()
        // Saved under another key: this device cannot open it.
        let sealed = try harness.write.encrypted(id, title: "Fake locked", html: "<p>Fake locked</p>", key: Kit.key(9))
        let stamp = harness.fake.nextStamp()
        harness.fake.put(FakeWriteServer.NoteRow(
            userId: Kit.testUser.value, id: id, createdAt: stamp, displayUpdatedAt: stamp, updatedAt: stamp,
            encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash
        ))
        await harness.unlockAndSettle()
        let actions = harness.actions()
        let locked = try harness.libraryNote(id)
        #expect(locked.decryptionFailed)
        #expect(!NoteActions.offersActions(for: locked))
        let before = try harness.localRow(id)
        let mark = harness.writeRequests.count

        #expect(!actions.setPinned(locked, true))
        #expect(!actions.moveToTrash(locked))
        await harness.session.settle()

        #expect(harness.queue.isEmpty)
        #expect(try harness.localRow(id) == before, "the row, ciphertext included, is as it was")
        #expect(harness.writes(since: mark).isEmpty)
    }

    @Test func aLockedNoteInTheTrashCanBeRestoredWithItsCiphertextUntouched() async throws {
        // The web's faded view offers restore and delete on every card, a locked one too.
        let harness = try await HostHarness()
        let id = SyncKit.id()
        let sealed = try harness.write.encrypted(id, title: "Fake locked", html: "<p>Fake locked</p>", key: Kit.key(9))
        let stamp = harness.fake.nextStamp()
        harness.fake.put(FakeWriteServer.NoteRow(
            userId: Kit.testUser.value, id: id, deletedAt: stamp, createdAt: stamp, displayUpdatedAt: stamp, updatedAt: stamp,
            encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash
        ))
        await harness.unlockAndSettle()
        let actions = harness.actions(now: Date())
        actions.loadFaded()
        guard case .loaded(let faded) = actions.faded, let note = faded.first else {
            Issue.record("no faded note: \(actions.faded)")
            return
        }
        #expect(note.note.decryptionFailed)
        let before = try harness.localRow(id)
        #expect(actions.restore(note))
        await harness.session.settle()
        let after = try harness.localRow(id)
        #expect(after.encryptedPayload == before.encryptedPayload && after.contentHash == before.contentHash && after.encryptionIv == before.encryptionIv)
        #expect(harness.fake.note(id)?.deletedAt == nil)
        #expect(harness.fake.note(id)?.encryptedPayload == sealed.ciphertext)
    }

    // MARK: A note in conflict

    /// It can be pinned, tagged, trashed and restored, as on the web, and stays in
    /// conflict. Only a permanent delete is refused: the other version would go with it.
    /// The conflict here is another device's delete, so nothing is sent: any write
    /// would put the note back.
    @Test func aNoteInConflictTakesEveryChangeButAPermanentDeleteAndStaysInConflict() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let tag = try harness.store.createTag(name: "Fake tag", at: Kit.now)
        await harness.session.settle()
        try harness.putInConflict(id)
        let actions = harness.actions()
        let mark = harness.writeRequests.count
        let before = try harness.localRow(id)
        let noteId = LowercaseUUID(id)!
        func stays(_ step: String) throws {
            let row = try harness.localRow(id)
            #expect(row.syncStatus == "conflict" && row.contentHash == before.contentHash && row.encryptedPayload == before.encryptedPayload, "\(step)")
            #expect(try harness.store.noteConflict(noteId: id) != nil, "\(step)")
        }

        #expect(actions.setPinned(try harness.libraryNote(id), true))
        #expect(try harness.localRow(id).pinned)
        #expect(actions.toggleTag(tag.id, onNote: noteId))
        #expect(actions.tags(ofNote: noteId).map(\.id) == [tag.id])
        try stays("pinned and tagged")
        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        #expect(try harness.localRow(id).deletedAt != nil)
        try stays("trashed")

        let queued = harness.queue
        actions.loadFaded()
        let faded = try #require({ if case .loaded(let notes) = actions.faded { notes.first } else { nil } }())
        #expect(faded.note.syncState == .conflict)
        #expect(!actions.deletePermanently(faded))
        #expect(actions.notice?.text == NoteActionCopy.resolveFirst)
        #expect(actions.deleteAllCandidates.isEmpty)
        #expect(throws: NoteMutationRefusal.noteInConflict) { try harness.store.deletePermanently(noteId: noteId, at: Kit.now) }
        #expect(try harness.store.deletePermanently(noteIds: [noteId], at: Kit.now) == 0)
        #expect(harness.queue == queued, "the refused delete queued nothing")

        #expect(actions.restore(faded))
        #expect(try harness.localRow(id).deletedAt == nil)
        try stays("restored")
        await harness.session.settle()
        #expect(harness.writes(since: mark) == ["POST tags"], "only the new tag: nothing goes out for a note another device deleted")
    }

    // MARK: The empty space of the tag line

    @Test func aStoredNoteNeverHasTheEmptySpaceOfTheTagLine() async throws {
        let harness = try await HostHarness()
        let id = try harness.serverNote()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        let noteId = LowercaseUUID(id)!
        #expect(actions.tagLine(noteId: noteId) == .shown, "a note from the library has its row")
        #expect(actions.moveToTrash(noteId: noteId))
        #expect(actions.tagLine(noteId: noteId) == .none, "in the trash")
        #expect(actions.restore(noteId: noteId))
        #expect(actions.tagLine(noteId: noteId) == .shown)
        actions.retire()
        #expect(actions.tagLine(noteId: noteId) == .none, "locked")
        #expect(actions.tagLine(noteId: LowercaseUUID(UUID())) == .none, "locked, with no row")
    }

    @Test func aDatabaseBehindShowsNoTagLineAndNoSpaceForOne() async throws {
        let harness = try await HostHarness()
        harness.fake.schemaVersion = 0
        await harness.unlockAndSettle()
        #expect(harness.session.databaseBehind != nil)
        #expect(harness.actions().tagLine(noteId: LowercaseUUID(UUID())) == .none)
    }

    // MARK: A note not yet synced

    @Test func pinTagAndTrashOfANoteNotYetSyncedGoOutBehindItsCreateInOrder() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        await harness.goOffline()
        let actions = harness.actions()
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake words", editor)
        #expect(saver.flush(.debounce))
        let noteId = saver.note.noteId
        guard case .success(let tag) = actions.createTag(named: "Fake offline") else {
            Issue.record("no tag")
            return
        }
        #expect(actions.toggleTag(tag.id, onNote: noteId))
        #expect(actions.setPinned(noteId: noteId, pinned: true))
        #expect(actions.moveToTrash(noteId: noteId))
        await harness.session.settle()
        #expect(harness.writes().isEmpty, "offline: nothing sent yet")

        // The link waits in a later batch than both creates.
        let batches = QueueBatches.build(try harness.store.pendingQueue())
        let linkBatch = try #require(batches.firstIndex { $0.contains { $0.entityType == "noteTag" } })
        let createBatches = batches.indices.filter { index in batches[index].contains { $0.operation == "create" } }
        #expect(createBatches.allSatisfy { $0 < linkBatch })

        harness.reachability.report(true)
        await harness.until { harness.session.isSyncing }
        await harness.session.settle()
        let writes = harness.writes()
        let firstNoteCreate = try #require(writes.firstIndex(of: "POST notes"))
        let firstTagCreate = try #require(writes.firstIndex(of: "POST tags"))
        let link = try #require(writes.firstIndex(of: "POST note_tags"))
        let patches = writes.indices.filter { writes[$0] == "PATCH notes" }
        #expect(patches.count == 2, "one pin, one trash: \(writes)")
        #expect(patches.allSatisfy { $0 > firstNoteCreate })
        #expect(link > firstNoteCreate && link > firstTagCreate)
        #expect(harness.writeRequests.allSatisfy { $0.table != "note_tags" || $0.method == "POST" })
        let server = try #require(harness.fake.note(noteId.value))
        #expect(server.pinned)
        #expect(server.deletedAt != nil)
        #expect(harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == tag.id })
        #expect(harness.queue.isEmpty)
    }

    @Test func aPermanentDeleteOfANeverSyncedNoteSendsOnlyAHarmlessDelete() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        await harness.goOffline()
        let actions = harness.actions(now: Date())
        let (saver, editor, _) = try harness.editor(nil)
        Kit.typeAtEnd("Fake words", editor)
        #expect(saver.flush(.debounce))
        let noteId = saver.note.noteId
        let tag = try actions.createTag(named: "Fake").get()
        #expect(actions.toggleTag(tag.id, onNote: noteId))
        #expect(actions.moveToTrash(noteId: noteId))
        actions.loadFaded()
        guard case .loaded(let faded) = actions.faded, let note = faded.first else {
            Issue.record("not in the trash")
            return
        }
        #expect(actions.deletePermanently(note))
        // Only the tag create and one note delete are left.
        #expect(harness.queue.map { "\($0.entityType) \($0.operation)" }.sorted() == ["note delete", "tag create"])
        #expect(try harness.store.note(id: noteId) == nil)
        #expect(try harness.store.noteTagLinks().isEmpty)

        harness.reachability.report(true)
        await harness.until { harness.session.isSyncing }
        await harness.session.settle()
        let writes = harness.writes()
        #expect(!writes.contains("POST notes"), "the note was never created on the server")
        #expect(!writes.contains("POST note_tags"))
        #expect(writes.filter { $0 == "DELETE notes" }.count == 1)
        #expect(harness.fake.note(noteId.value) == nil)
        #expect(harness.queue.isEmpty)
    }

    // MARK: Tag names

    @Test(arguments: ["", "   ", "\t\n", String(repeating: "x", count: 21), String(repeating: "😀", count: 11), "FAKE TAG", " fake tag "])
    func aBadTagNameIsRefusedBeforeAnyWrite(name: String) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        guard case .success = actions.createTag(named: "Fake tag"), case .success(let other) = actions.createTag(named: "Fake other") else {
            Issue.record("the first tags were refused")
            return
        }
        await harness.session.settle()
        let tagsBefore = try harness.store.tagList()
        let queueBefore = harness.queue
        let mark = harness.writeRequests.count

        guard case .failure(let error) = actions.createTag(named: name) else {
            Issue.record("\(name.debugDescription) was taken")
            return
        }
        #expect(TagActionErrorCase(error) == .name)
        guard case .failure(let renameError) = actions.renameTag(other, to: name) else {
            Issue.record("renamed to \(name.debugDescription)")
            return
        }
        #expect(TagActionErrorCase(renameError) == .name)
        // And below the actions, in the store.
        #expect(throws: NoteMutationRefusal.self) { try harness.store.createTag(name: name, at: Kit.now) }
        #expect(throws: NoteMutationRefusal.self) { try harness.store.renameTag(tagId: LowercaseUUID(other.id)!, to: name, at: Kit.now) }

        await harness.session.settle()
        #expect(try harness.store.tagList() == tagsBefore)
        #expect(harness.queue == queueBefore)
        #expect(harness.writes(since: mark).isEmpty)
    }

    @Test func twentyCharactersAndTwentyCodeUnitsAreAllowed() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        guard case .success = actions.createTag(named: String(repeating: "x", count: 20)) else {
            Issue.record("20 characters refused")
            return
        }
        guard case .success(let emoji) = actions.createTag(named: "  " + String(repeating: "😀", count: 10) + "  ") else {
            Issue.record("10 emoji (20 code units) refused")
            return
        }
        #expect(emoji.name == String(repeating: "😀", count: 10), "trimmed")
    }

    // MARK: The trash past 30 days

    @Test func aNoteInTheTrashPast30DaysIsHiddenAndNothingDeletesIt() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let expired = try await harness.syncedNote(title: "Fake expired")
        let recent = try await harness.syncedNote(title: "Fake recent")
        let now = Date()
        let actions = harness.actions(now: now)
        #expect(actions.moveToTrash(try harness.libraryNote(expired)))
        #expect(actions.moveToTrash(try harness.libraryNote(recent)))
        await harness.session.settle()
        // 30 days and a minute ago: past the window.
        try harness.setDeletedAt(expired, now.addingTimeInterval(-(30 * 86_400 + 60)))
        let mark = harness.writeRequests.count

        actions.loadFaded()
        guard case .loaded(let faded) = actions.faded else {
            Issue.record("faded did not load")
            return
        }
        #expect(faded.map(\.id.value) == [recent])
        #expect(try harness.libraryNotes().isEmpty, "neither shows in the library")
        // "Delete all" deletes what it showed, and only that.
        #expect(actions.deleteAllFaded(actions.deleteAllCandidates) == 1)
        await harness.session.syncAndWait()
        await harness.session.settle()

        #expect(try harness.store.note(id: LowercaseUUID(expired)!) != nil, "the expired note is still here")
        #expect(harness.fake.note(expired) != nil, "and on the server")
        let deletes = harness.writeRequests.dropFirst(mark).filter { $0.method == "DELETE" }
        #expect(deletes.count == 1)
        #expect(deletes.first?.rawQuery.contains(recent) == true)
    }

    // MARK: Another device got there first

    @Test func restoringANoteAnotherDevicePermanentlyDeletedBringsItBackAsTheWebDoes() async throws {
        // The web's restore writes `deleted_at`; zero rows rebuild the row from the local
        // copy (`syncEngine.ts`). iOS does the same: the reader chose to keep it.
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions(now: Date())
        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        await harness.session.settle()
        harness.fake.otherDeviceDeletes(id)

        actions.loadFaded()
        let note = try #require(try actions.loadedFaded().first)
        #expect(actions.restore(note))
        await harness.session.settle()
        let server = try #require(harness.fake.note(id))
        #expect(server.deletedAt == nil)
        #expect(try harness.libraryNotes().map(\.id.value) == [id])
    }

    @Test func permanentlyDeletingANoteAnotherDeviceRestoredDeletesItAsTheWebDoes() async throws {
        // A hard delete is unconditional on the web and here (168-2's notes).
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions(now: Date())
        #expect(actions.moveToTrash(try harness.libraryNote(id)))
        await harness.session.settle()
        // Another device restores it; no realtime reaches this one.
        var row = try #require(harness.fake.note(id))
        row.deletedAt = nil
        harness.fake.put(row)

        actions.loadFaded()
        let note = try #require(try actions.loadedFaded().first)
        #expect(actions.deletePermanently(note))
        await harness.session.settle()
        #expect(harness.fake.note(id) == nil)
    }

    @Test func deletingATagAnotherDeviceAlreadyDeletedSendsOneHarmlessDelete() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        let tag = try actions.createTag(named: "Fake gone").get()
        await harness.session.settle()
        harness.fake.otherDeviceDeletesTag(tag.id)
        let mark = harness.writeRequests.count
        #expect(actions.deleteTag(tag))
        #expect(!actions.deleteTag(tag), "a second tap does nothing")
        await harness.session.settle()
        #expect(harness.writes(since: mark) == ["DELETE tags"])
        #expect(harness.queue.isEmpty, "nothing left blocked or retrying")
    }

    @Test func renamingToANameAnotherDeviceJustTookIsHeldAndOverwritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let actions = harness.actions()
        let tag = try actions.createTag(named: "Fake mine").get()
        await harness.session.settle()
        // Another device made "Fake theirs"; this device has not pulled it.
        let stamp = harness.fake.nextStamp()
        let theirs = SyncKit.id()
        harness.fake.putTag(.init(userId: Kit.testUser.value, id: theirs, name: "Fake theirs", color: "gold", createdAt: stamp, updatedAt: stamp))

        if case .failure(let error) = actions.renameTag(tag, to: "Fake theirs") {
            Issue.record("refused here: \(error); this device does not know the other tag yet")
        }
        await harness.session.settle()
        #expect(harness.fake.tagsById[theirs]?.name == "Fake theirs")
        #expect(harness.fake.tagsById[tag.id]?.name == "Fake mine", "the server kept the old name")
        // Blocked, as on the web, so it shows as a change that did not sync.
        #expect(harness.queue.map(\.status) == ["blocked"])
    }

    @Test func aTagMadeWithTheNameOfATagJustDeletedKeepsItsOwnLinks() async throws {
        // Without the wait, the create's name clash adopted the deleted tag, moved the
        // new tag's links onto it, and the delete then took them with it.
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let noteId = LowercaseUUID(try await harness.syncedNote())!
        let actions = harness.actions()
        let old = try actions.createTag(named: "Fake work").get()
        await harness.session.settle()
        #expect(harness.fake.tagsById[old.id] != nil)

        // The session stays offline; the test drains one entry at a time, the create
        // first, as the queue sorts it, so the create meets the old tag still there.
        await harness.goOffline()
        #expect(actions.deleteTag(old))
        guard case .success(let new) = actions.createTag(named: "Fake work") else {
            Issue.record("the name of a deleted tag was refused")
            return
        }
        #expect(actions.toggleTag(new.id, onNote: noteId))
        let transport = try ServerSyncTransport(store: harness.store, server: try harness.write.server(), testAccount: Kit.testAccount)
        let drain = SyncDrain(store: harness.store, transport: transport, policy: .immediate, concurrencyLimit: 1)
        for _ in 0..<4 where !harness.queue.isEmpty {
            _ = try await drain.drain()
        }

        #expect(harness.fake.tagsById[old.id] == nil)
        #expect(harness.fake.tagsById[new.id]?.name == "Fake work")
        #expect(harness.fake.links.contains { $0.noteId == noteId.value && $0.tagId == new.id })
        #expect(try harness.store.tagList().map(\.id) == [new.id])
        #expect(harness.queue.isEmpty)
    }

    // MARK: Lock mid-change

    @Test(arguments: ["lock", "sign-out"])
    func nothingIsWrittenOrSentAfterTheVaultCloses(path: String) async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions()
        let note = try harness.libraryNote(id)
        let session = harness.session
        // The key clears first: the sync stops, and the actions refuse from then on.
        harness.holder.clear()
        #expect(throws: LocalChangeStopped.self) { try session.applyLocalChange({ try $0.setPinned(noteId: note.id, pinned: true, at: Kit.now) }, changed: { $0 }) }
        #expect(!actions.setPinned(note, true))
        #expect(!actions.moveToTrash(note))
        if path == "sign-out" { harness.host.clearLocalData() } else { harness.host.vaultClosing() }
        let mark = harness.fake.requests.count
        #expect(!actions.setPinned(note, true))
        #expect(!actions.moveToTrash(note))
        if case .success = actions.createTag(named: "Fake late") { Issue.record("a tag was made after the lock") }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.fake.requests.count == mark)
        if path == "lock" {
            let reopened = try Kit.open(harness.directory)
            #expect(try reopened.queueEntries().isEmpty, "nothing half-applied")
            #expect(try reopened.note(id: note.id)?.pinned == false)
        } else {
            #expect(harness.files().isEmpty)
        }
    }

    // MARK: Double taps

    @Test func aSecondTapChangesNothingAndSendsNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let id = try await harness.syncedNote()
        let actions = harness.actions(now: Date())
        let note = try harness.libraryNote(id)
        let pushes = harness.session.pushRuns
        let reloads = harness.localChanges
        let mark = harness.writeRequests.count

        #expect(actions.setPinned(note, true))
        #expect(!actions.setPinned(note, true))
        #expect(harness.queue.count == 1)
        // One reload for the change, before anything is sent.
        #expect(harness.localChanges == reloads + 1)
        await harness.session.settle()
        #expect(harness.writes(since: mark) == ["PATCH notes"])
        #expect(harness.session.pushRuns == pushes + 1)

        let pinned = try harness.libraryNote(id)
        #expect(actions.moveToTrash(pinned))
        #expect(!actions.moveToTrash(pinned))
        await harness.session.settle()
        #expect(harness.writes(since: mark) == ["PATCH notes", "PATCH notes"])
    }

    @Test func pinDoesNotMoveTheNoteInTimeOrItsContentVersion() async throws {
        // The web's list keeps the note's date on a pin, and the server's
        // `display_updated_at` does not move. The pin write never touches the content
        // version this device last saw (168-2).
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let older = try await harness.syncedNote(title: "Fake older")
        let newer = try await harness.syncedNote(title: "Fake newer")
        let before = try harness.localRow(older)
        let actions = harness.actions()
        #expect(actions.setPinned(try harness.libraryNote(older), true))
        let pinnedRow = try harness.localRow(older)
        #expect(pinnedRow.updatedAt == before.updatedAt)
        #expect(pinnedRow.serverUpdatedAtRaw == before.serverUpdatedAtRaw)
        #expect(pinnedRow.lastSyncedAt == before.lastSyncedAt)
        #expect(pinnedRow.confirmedContentHash == before.confirmedContentHash)
        await harness.session.settle()
        let after = try harness.localRow(older)
        #expect(after.serverUpdatedAtRaw == before.serverUpdatedAtRaw, "the confirmed pin left the content version alone")
        #expect(after.syncStatus == "synced")
        // Sorted as the web sorts: pinned first, then newest edit.
        let order = LibrarySection.group(try harness.libraryNotes(), now: Date()).flatMap(\.notes).map(\.id.value)
        #expect(order == [older, newer])
    }
}

/// `TagActionError` without its payload, for a membership check.
enum TagActionErrorCase: Equatable {
    case name, notSaved
    init(_ error: NoteActions.TagActionError) {
        switch error {
        case .name: self = .name
        case .notSaved: self = .notSaved
        }
    }
}
