#if DEBUG
import SwiftUI
import UIKit
@testable import YidhanCore
@testable import YidhanStore

// Issue 353 in the app, against the in-memory server: a save forced to fail at a lock,
// an auto-lock, and in the background before a kill. Each time the words are kept as a
// sealed draft, offered after the unlock, restored on a tap, saved and synced. Part of
// `-SyncSelfCheck`. In this lab a lock and an auto-lock both end in
// `VaultKeyHolder.clear()`, as `AppSession` ends them.
extension SyncSelfCheck {
    private static let behind = SchemaCompatibility.databaseBehind(appliedVersion: 0, requiredVersion: 1)

    private func serverNote(_ lab: SyncLab, _ session: NoteSyncSession, title: String) async throws -> LowercaseUUID {
        let id = UUID().uuidString.lowercased()
        _ = try lab.server.otherDeviceSaves(id, title: title, html: "<p>Fake words</p>", keys: lab.keys)
        await session.syncAndWait()
        guard let noteId = LowercaseUUID(id), session.storedNote(noteId) != nil else { throw Failure(description: "the note did not pull") }
        return noteId
    }

    private func draftFiles(_ lab: SyncLab) -> [String] {
        lab.files().filter { $0.hasSuffix(".draft") }
    }

    /// Unlocks again and checks the offer, then restores it on a "tap" and checks the
    /// save and the sync. Returns the restored model.
    private func unlockAndRestore(_ lab: SyncLab, _ noteId: LowercaseUUID, expect words: String, title: String) async throws -> NoteScreenModel {
        let (session, notes) = try await open(lab)
        try expect(notes.keptDrafts.offer(for: noteId)?.draft?.html == words, "not offered: \(notes.keptDrafts.offers.count) offers")
        guard let model = notes.model(for: noteId), let controller = model.controller, let saver = model.autosaver else {
            throw Failure(description: "the note did not open")
        }
        try expect(!saver.holdsUnsavedWords, "the draft was applied before the tap")
        _ = controller
        try expect(notes.restoreDraft(noteId) == nil, "the restore was refused")
        try expect(saver.state == .savedLocally, "the restored words did not save: \(saver.state)")
        try expect(model.titleView.text == title, "title \(model.titleView.text)")
        try expect(draftFiles(lab).isEmpty, "the draft stayed: \(draftFiles(lab))")
        await session.settle()
        guard let row = lab.server.row(noteId.value), let payload = row.encryptedPayload, let iv = row.encryptionIv else {
            throw Failure(description: "no server row")
        }
        let synced = try NoteCipher.decrypt(ciphertext: payload, iv: iv, noteId: noteId, userId: SyncLab.user, keys: lab.keys)
        try expect(synced.content == words && synced.title == title, "the server holds \(synced.content)")
        return model
    }

    /// Lock: the database refuses writes as the vault locks.
    func keptAtLock(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let id = try await serverNote(lab, session, title: "Fake lock note")
        guard let model = notes.model(for: id), let controller = model.controller else { throw Failure(description: "did not open") }
        SyncLab.type(" and last words", in: controller)
        lab.host.schemaGate.update(Self.behind)
        lab.lock()
        try expect(lab.holder.isEmpty && notes.isRetired, "the lock did not finish")
        try expect(draftFiles(lab).count == 1, "drafts: \(draftFiles(lab))")
        lab.host.schemaGate.update(.ok(appliedVersion: 1))
        _ = try await unlockAndRestore(lab, id, expect: "<p>Fake words and last words</p>", title: "Fake lock note")
        return "kept, offered, restored on a tap, saved and synced"
    }

    /// Auto-lock: a new note whose title went over the limit in the last moments.
    func keptAtAutoLock(_ lab: SyncLab) async throws -> String? {
        let (_, notes) = try await open(lab)
        guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else {
            throw Failure(description: "no new note")
        }
        SyncLab.type("Fake words of a new note", in: controller)
        model.titleView.text = String(repeating: "Fake long title ", count: 14)
        model.commitComposition()
        lab.lock()
        try expect(draftFiles(lab).count == 1, "drafts: \(draftFiles(lab))")

        let (session, again) = try await open(lab)
        try expect(again.keptDrafts.standing(id) == .newNote, "standing \(again.keptDrafts.standing(id))")
        guard let restored = again.model(for: id), let saver = restored.autosaver else { throw Failure(description: "the kept new note did not open") }
        try expect(again.restoreDraft(id) == nil, "refused")
        try expect(saver.state == .failed(.titleTooLong), "the long title saved: \(saver.state)")
        try expect(draftFiles(lab).count == 1, "the draft went with the words unsaved")
        restored.titleView.text = "Fake short title"
        restored.commitComposition()
        try expect(restored.flush(.debounce), "the shorter title did not save")
        try expect(draftFiles(lab).isEmpty, "the draft stayed: \(draftFiles(lab))")
        await session.settle()
        try expect(lab.server.row(id.value) != nil, "not on the server")
        return "kept, restored, saved once the title was shortened"
    }

    /// Background, then the app is killed before it returns.
    func keptAtBackgroundThenKill(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let id = try await serverNote(lab, session, title: "Fake background note")
        guard let model = notes.model(for: id), let controller = model.controller else { throw Failure(description: "did not open") }
        SyncLab.type(" and background words", in: controller)
        lab.host.schemaGate.update(Self.behind)
        notes.flushAll(.background)
        try expect(draftFiles(lab).count == 1, "drafts: \(draftFiles(lab))")
        try expect(model.autosaver?.holdsUnsavedWords == true, "the words left the screen")
        try expect(notes.keptDrafts.offers.isEmpty, "offered while still on screen")
        // Killed: no lock flush, nothing else runs.
        notes.retire()
        lab.lock()
        lab.host.schemaGate.update(.ok(appliedVersion: 1))
        _ = try await unlockAndRestore(lab, id, expect: "<p>Fake words and background words</p>", title: "Fake background note")
        return "kept in the background, offered after the kill, restored and synced"
    }

    /// The draft-write itself fails: the lock still happens, and the next unlock says so.
    func lockWithADraftThatCannotBeWritten(_ lab: SyncLab) async throws -> String? {
        let (_, notes) = try await open(lab)
        guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else {
            throw Failure(description: "no new note")
        }
        SyncLab.type("Fake words", in: controller)
        model.titleView.text = String(repeating: "Fake long title ", count: 14)
        model.commitComposition()
        notes.keptDrafts.drafts.beforeWrite = { _ in throw Failure(description: "fake refusal") }
        lab.lock()
        try expect(lab.holder.isEmpty && notes.isRetired, "the lock did not finish")
        try expect(draftFiles(lab).isEmpty, "a draft was written")
        let (_, again) = try await open(lab)
        try expect(again.keptDrafts.wordsWereLost, "the loss was silent")
        return "locked; the next unlock says words could not be kept"
    }

    /// Two drafts of one note: the one chosen in the Review sheet is the one the note
    /// screen offers and restores; the other is offered after.
    func twoDraftsRestoreTheChosenOne(_ lab: SyncLab) async throws -> String? {
        let (session, notes) = try await open(lab)
        let id = try await serverNote(lab, session, title: "Fake two drafts")
        guard let model = notes.model(for: id), let controller = model.controller else { throw Failure(description: "did not open") }
        SyncLab.type(" first", in: controller)
        lab.host.schemaGate.update(Self.behind)
        lab.lock()
        // The reader opens the note and types other words without a restore; that save
        // fails too.
        lab.host.schemaGate.update(.ok(appliedVersion: 1))
        let (_, second) = try await open(lab)
        guard let next = second.model(for: id), let nextController = next.controller else { throw Failure(description: "did not reopen") }
        SyncLab.type(" second", in: nextController)
        lab.host.schemaGate.update(Self.behind)
        lab.lock()
        try expect(draftFiles(lab).count == 2, "drafts: \(draftFiles(lab))")
        lab.host.schemaGate.update(.ok(appliedVersion: 1))

        let (settled, notes3) = try await open(lab)
        let first = "<p>Fake words first</p>", later = "<p>Fake words second</p>"
        guard let older = notes3.keptDrafts.offers.first(where: { $0.draft?.html == first }) else { throw Failure(description: "the older draft is not offered") }
        try expect(notes3.keptDrafts.offer(for: id)?.draft?.html == later, "the newest is not offered first")
        notes3.keptDrafts.choose(older)
        guard let screen = notes3.model(for: id), let saver = screen.autosaver else { throw Failure(description: "did not open") }
        // As the note screen's Restore does: the slot of the draft it shows.
        guard let shown = notes3.keptDrafts.offer(for: id), shown == older else { throw Failure(description: "the screen does not show the chosen draft") }
        try expect(notes3.restoreDraft(id, slot: shown.slot) == nil, "refused")
        try expect(saver.state == .savedLocally, "did not save: \(saver.state)")
        try expect(notes3.keptDrafts.offer(for: id)?.draft?.html == later, "the other draft is not offered after")
        try expect(draftFiles(lab).count == 1, "drafts: \(draftFiles(lab))")
        await settled.settle()
        guard let row = lab.server.row(id.value), let payload = row.encryptedPayload, let iv = row.encryptionIv else { throw Failure(description: "no server row") }
        let synced = try NoteCipher.decrypt(ciphertext: payload, iv: iv, noteId: id, userId: SyncLab.user, keys: lab.keys)
        try expect(synced.content == first, "the server holds \(synced.content)")
        return "the chosen draft restored and synced; the other still offered"
    }

    /// A draft kept before a note's first save is never restored over a version saved
    /// and synced since: Copy and Discard only.
    func aDraftWithNoBaseIsNotRestoredOverALaterSave(_ lab: SyncLab) async throws -> String? {
        let (_, notes) = try await open(lab)
        guard let id = notes.newNote(), let model = notes.model(for: id), let controller = model.controller else {
            throw Failure(description: "no new note")
        }
        SyncLab.type("Fake kept words", in: controller)
        model.titleView.text = String(repeating: "Fake long title ", count: 14)
        model.commitComposition()
        lab.lock()
        try expect(draftFiles(lab).count == 1, "drafts: \(draftFiles(lab))")

        let (session, again) = try await open(lab)
        guard let screen = again.model(for: id), let screenController = screen.controller else { throw Failure(description: "the kept new note did not open") }
        SyncLab.type("Fake later words", in: screenController)
        screen.titleView.text = "Fake later title"
        screen.commitComposition()
        try expect(screen.flush(.debounce), "the later words did not save")
        await session.settle()
        try expect(session.storedNote(id)?.syncStatus == "synced", "not synced")
        try expect(again.keptDrafts.standing(id) == .changedHere, "standing \(again.keptDrafts.standing(id))")
        try expect(again.restoreDraft(id) == .notRestorable(.changedHere), "restored over the later save")
        try expect(again.keptDrafts.copyText(id) != nil, "no Copy")
        guard let row = lab.server.row(id.value), let payload = row.encryptedPayload, let iv = row.encryptionIv else { throw Failure(description: "no server row") }
        let synced = try NoteCipher.decrypt(ciphertext: payload, iv: iv, noteId: id, userId: SyncLab.user, keys: lab.keys)
        try expect(synced.content == "<p>Fake later words</p>", "the server holds \(synced.content)")
        return "refused; Copy and Discard still offered"
    }
}

/// Builds the gallery's kept-draft states: one note whose lock-time save failed, and a
/// recorded loss, then unlocks again. Returns the new `SyncedNotes` and the note's id.
@MainActor
enum KeptDraftGallery {
    static let states: Set<String> = ["kept-library", "kept-note", "kept-sheet"]

    static func prepare(_ lab: SyncLab, notes: SyncedNotes, noteId: LowercaseUUID) async -> SyncedNotes? {
        guard let model = notes.model(for: noteId), let controller = model.controller else { return nil }
        SyncLab.type(" Fake words typed just before the lock.", in: controller)
        lab.host.schemaGate.update(.databaseBehind(appliedVersion: 0, requiredVersion: 1))
        lab.lock()
        lab.host.schemaGate.update(.ok(appliedVersion: 1))
        lab.server.isOffline = true
        guard lab.unlock(), let session = lab.session else { return nil }
        await session.settle()
        let again = SyncedNotes(session: session, keyHolder: lab.holder)
        again.keptDrafts.drafts.recordLoss()
        again.keptDrafts.reload()
        return again
    }
}
#endif

#if DEBUG
/// `-GallerySnapshot`: the gallery draws its own window into `Library/Caches/gallery-snapshot.png`
/// a few seconds after it is built. `simctl io screenshot` can capture another booted
/// simulator's display when several run at once; this cannot.
@MainActor
enum GallerySnapshot {
    static var isRequested: Bool { ProcessInfo.processInfo.arguments.contains("-GallerySnapshot") }

    static func takeSoon() {
        guard isRequested else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
                  let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
            // `-GalleryDark` / `-GalleryLight` set the style on the window itself.
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-GalleryDark") { scene.windows.forEach { $0.overrideUserInterfaceStyle = .dark } }
            if arguments.contains("-GalleryLight") { scene.windows.forEach { $0.overrideUserInterfaceStyle = .light } }
            try? await Task.sleep(for: .seconds(1))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try? image.pngData()?.write(to: caches.appending(path: "gallery-snapshot.png"))
            print("GALLERY-SNAPSHOT WRITTEN")
        }
    }
}
#endif
