import Foundation
import Observation
import YidhanCore

/// Pin, tags, trash and delete for the test account's library, note screen and faded view
/// (milestone 172, session 1).
///
/// It exists only beside an open `NoteSyncSession`, which `NoteSyncHost` opens for the
/// configured test account only. Every other account has none, so no control that
/// writes is ever shown to it. Each change goes through `applyLocalChange`: one store
/// transaction, then one library reload and one push request. Nothing waits for the
/// network.
///
/// Rules before the store's own checks:
/// - A locked note (its ciphertext will not open) cannot be pinned, tagged or trashed
///   from the library, as on the web, where a locked card has no pin or delete. In the
///   faded view it can be restored or deleted, as on the web. None of these touches its
///   ciphertext.
/// - A note in conflict refuses every change and says why. Nothing is queued for it.
/// - A trash made here saves and closes the note's open screen first
///   (`closeOpenNote`). If that save fails, the trash does not happen.
@MainActor
@Observable
public final class NoteActions {
    public enum FadedState: Equatable, Sendable {
        case idle
        case loaded([FadedNote])
        case failed
    }

    /// A short line after an action. `undo` is the note a trash can be undone for.
    public struct Notice: Equatable, Sendable {
        public let id: Int
        public let text: String
        public let undo: LowercaseUUID?
    }

    /// Why a tag change was refused.
    public enum TagActionError: Error, Equatable, Sendable {
        case name(TagNameProblem)
        case notSaved

        public var message: String {
            switch self {
            case .name(let problem): problem.message
            case .notSaved: TagCopy.saveFailed
            }
        }
    }

    public let session: NoteSyncSession
    /// Every tag here, by name.
    public private(set) var tags: [LibraryTag] = []
    public private(set) var faded: FadedState = .idle
    public private(set) var notice: Notice?
    /// Moves on every store change. `tags(ofNote:)` reads it, so a view that shows a
    /// note's tags redraws when a link changes, which `tags` alone does not show.
    public private(set) var changes = 0

    /// Saves and closes the open screen of a note before this device trashes it. False
    /// when the save failed with words unsaved. Set by the app; nil closes nothing.
    @ObservationIgnored public var closeOpenNote: ((LowercaseUUID) -> Bool)?

    @ObservationIgnored private let keys: () -> MasterKey?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var noticeCount = 0
    @ObservationIgnored private var fadedShown = false

    public init(session: NoteSyncSession, keys: @escaping () -> MasterKey?, now: @escaping () -> Date = Date.init) {
        self.session = session
        self.keys = keys
        self.now = now
        reloadTags()
    }

    /// After the store changed, here or from a pull or realtime: the tags again, and the
    /// faded view if it is open.
    public func storeChanged() {
        changes += 1
        reloadTags()
        if fadedShown { loadFaded() }
    }

    public func reloadTags() {
        guard !session.isClosed else {
            tags = []
            return
        }
        tags = (try? session.store.tagList()) ?? tags
    }

    public func dismissNotice(_ id: Int? = nil) {
        guard id == nil || notice?.id == id else { return }
        notice = nil
    }

    // MARK: Notes

    /// Whether the library row of `note` offers pin, tags and delete: not locked.
    public static func offersActions(for note: LibraryNote) -> Bool {
        !note.decryptionFailed
    }

    @discardableResult
    public func setPinned(_ note: LibraryNote, _ pinned: Bool) -> Bool {
        guard Self.offersActions(for: note), !refusedForConflict(note) else { return false }
        return setPinned(noteId: note.id, pinned: pinned)
    }

    /// From the note screen, whose note opened, so it is not locked.
    @discardableResult
    public func setPinned(noteId: LowercaseUUID, pinned: Bool) -> Bool {
        change { try $0.setPinned(noteId: noteId, pinned: pinned, at: self.now()) }
    }

    @discardableResult
    public func moveToTrash(_ note: LibraryNote) -> Bool {
        guard Self.offersActions(for: note), !refusedForConflict(note) else { return false }
        return moveToTrash(noteId: note.id)
    }

    /// Trash, with the open screen saved and closed first. On success, the web's line
    /// with Undo.
    @discardableResult
    public func moveToTrash(noteId: LowercaseUUID) -> Bool {
        if let closeOpenNote, !closeOpenNote(noteId) { return false }
        let moved = change { try $0.moveToTrash(noteId: noteId, at: self.now()) }
        if moved { show(NoteActionCopy.movedToFaded, undo: noteId) }
        return moved
    }

    /// The Undo on the trash line.
    public func undoTrash(_ noteId: LowercaseUUID) {
        dismissNotice()
        if change(quiet: true, { try $0.restoreFromTrash(noteId: noteId, at: self.now()) }) {
            show(NoteActionCopy.restored)
        } else {
            show(NoteActionCopy.undoFailed)
        }
    }

    // MARK: The faded view

    /// Reads the trash. Call when the faded view opens; it then follows every change.
    public func loadFaded() {
        fadedShown = true
        guard !session.isClosed, let keys = keys() else {
            faded = .failed
            return
        }
        do {
            faded = .loaded(try session.store.fadedNotes(keys: keys, keysUserId: session.userId, now: now()))
        } catch {
            faded = .failed
        }
    }

    /// The faded view closed: its notes leave memory.
    public func closeFaded() {
        fadedShown = false
        faded = .idle
    }

    @discardableResult
    public func restore(_ note: FadedNote) -> Bool {
        guard !refusedForConflict(note.note) else { return false }
        let restored = change { try $0.restoreFromTrash(noteId: note.id, at: self.now()) }
        if restored { show(NoteActionCopy.restored) }
        return restored
    }

    /// After the question, in the web's words, was answered.
    @discardableResult
    public func deletePermanently(_ note: FadedNote) -> Bool {
        guard !refusedForConflict(note.note) else { return false }
        let deleted = change { try $0.deletePermanently(noteId: note.id, at: self.now()) }
        if deleted { show(NoteActionCopy.permanentlyDeleted) }
        return deleted
    }

    /// "Delete all", for the notes the faded view shows. Notes in conflict stay.
    @discardableResult
    public func deleteAllFaded() -> Int {
        guard case .loaded(let notes) = faded else { return 0 }
        let ids = notes.filter { $0.note.syncState != .conflict }.map(\.id)
        guard !ids.isEmpty else { return 0 }
        do {
            let deleted = try session.applyLocalChange({ try $0.deletePermanently(noteIds: ids, at: self.now()) }, changed: { $0 > 0 })
            storeChanged()
            show(deleted > 0 ? NoteActionCopy.allDeleted : NoteActionCopy.emptyFailed)
            return deleted
        } catch {
            show(NoteActionCopy.emptyFailed)
            return 0
        }
    }

    // MARK: Tags

    public func tags(ofNote noteId: LowercaseUUID) -> [LibraryTag] {
        _ = changes
        guard !session.isClosed else { return [] }
        return (try? session.store.tags(ofNote: noteId)) ?? []
    }

    /// Adds the tag to the note, or takes it off.
    @discardableResult
    public func toggleTag(_ tagId: String, onNote noteId: LowercaseUUID) -> Bool {
        guard let tag = LowercaseUUID(tagId) else { return false }
        let has = tags(ofNote: noteId).contains { $0.id == tagId }
        return change { store in
            if has { return try store.removeTag(tagId: tag, fromNote: noteId, at: self.now()) }
            return try store.addTag(tagId: tag, toNote: noteId, at: self.now())
        }
    }

    /// The name is checked before anything is written.
    public func createTag(named name: String) -> Result<LibraryTag, TagActionError> {
        if case .failure(let problem) = TagNameRule.validate(name, existing: tags) { return .failure(.name(problem)) }
        do {
            let tag = try session.applyLocalChange({ try $0.createTag(name: name, at: self.now()) }, changed: { _ in true })
            storeChanged()
            return .success(tag)
        } catch NoteMutationRefusal.tagName(let problem) {
            return .failure(.name(problem))
        } catch {
            return .failure(.notSaved)
        }
    }

    /// A new name; the colour stays.
    public func renameTag(_ tag: LibraryTag, to name: String) -> Result<Void, TagActionError> {
        guard let id = LowercaseUUID(tag.id) else { return .failure(.notSaved) }
        if case .failure(let problem) = TagNameRule.validate(name, existing: tags, excluding: tag.id) { return .failure(.name(problem)) }
        do {
            try session.applyLocalChange({ try $0.renameTag(tagId: id, to: name, at: self.now()) }, changed: { $0 })
            storeChanged()
            return .success(())
        } catch NoteMutationRefusal.tagName(let problem) {
            return .failure(.name(problem))
        } catch {
            return .failure(.notSaved)
        }
    }

    /// Deletes the tag and its links here, as the web does, with no question.
    @discardableResult
    public func deleteTag(_ tag: LibraryTag) -> Bool {
        guard let id = LowercaseUUID(tag.id) else { return false }
        return change { try $0.deleteTag(tagId: id, at: self.now()) }
    }

    // MARK: Inside

    private func refusedForConflict(_ note: LibraryNote) -> Bool {
        guard note.syncState == .conflict else { return false }
        show(NoteActionCopy.resolveFirst)
        return true
    }

    /// One change through the session. False when nothing changed or it was refused; a
    /// refusal shows why, unless `quiet`.
    private func change(quiet: Bool = false, _ body: (LocalNoteDatabase) throws -> Bool) -> Bool {
        do {
            let changed = try session.applyLocalChange(body, changed: { $0 })
            if changed { storeChanged() }
            return changed
        } catch NoteMutationRefusal.noteInConflict {
            if !quiet { show(NoteActionCopy.resolveFirst) }
            return false
        } catch {
            if !quiet { show(NoteActionCopy.notSaved) }
            return false
        }
    }

    private func show(_ text: String, undo: LowercaseUUID? = nil) {
        noticeCount += 1
        notice = Notice(id: noticeCount, text: text, undo: undo)
    }
}
