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
/// - A note in conflict can be pinned, tagged, trashed and restored, as on the web, and
///   stays in conflict. It refuses a permanent delete and says why.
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
    @ObservationIgnored private var tagCache: (revision: Int, changes: Int, tags: [LibraryTag])?
    @ObservationIgnored private var keyObservation: KeyClearObservation?
    /// True once the key cleared: everything decrypted is gone and nothing changes.
    public private(set) var isRetired = false

    /// `keyHolder`: when its key clears (lock, auto-lock, sign-out), the trashed notes,
    /// the tags and the notice leave memory, as the open screens do (168-5).
    public init(session: NoteSyncSession, keys: @escaping () -> MasterKey?, keyHolder: VaultKeyHolder? = nil, now: @escaping () -> Date = Date.init) {
        self.session = session
        self.keys = keys
        self.now = now
        keyObservation = keyHolder?.observeWillClear { [weak self] in
            MainActor.assumeIsolated { self?.retire() }
        }
    }

    /// Drops the trashed notes, the tags and the notice, and refuses every change after.
    public func retire() {
        keyObservation?.cancel()
        keyObservation = nil
        isRetired = true
        fadedShown = false
        faded = .idle
        notice = nil
        tagCache = nil
        changes += 1
    }

    /// Every tag here, by name. Read again after every store change, here or from a pull
    /// or realtime: it reads the session's revision, so a view showing it redraws.
    public var tags: [LibraryTag] {
        let revision = session.revision
        let count = changes
        guard !isRetired, !session.isClosed else { return [] }
        if let cache = tagCache, cache.revision == revision, cache.changes == count { return cache.tags }
        let fresh = (try? session.store.tagList()) ?? tagCache?.tags ?? []
        tagCache = (revision, count, fresh)
        return fresh
    }

    /// After the store changed, here or from a pull or realtime: the tags again, and the
    /// faded view if it is open.
    public func storeChanged() {
        guard !isRetired else { return }
        changes += 1
        if fadedShown { loadFaded() }
    }

    public func reloadTags() {
        guard !isRetired else { return }
        changes += 1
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

    /// Whether the note screen offers pin, tags and delete: only once the note has a row.
    /// A new note gets one at its first save; before that there is nothing to change.
    public func offersActions(noteId: LowercaseUUID) -> Bool {
        _ = session.revision
        _ = changes
        guard !isRetired, !session.isClosed, let row = session.storedNote(noteId) else { return false }
        return row.deletedAt == nil
    }

    /// What stands in the tag line's place, over the title of an open note.
    public enum TagLine: Equatable, Sendable {
        /// The line, which opens the tag picker.
        case shown
        /// Only its height. A new note has no row, so it cannot be tagged yet; without the
        /// space, the line would push the title and the body down at the first save.
        case emptySpace
        /// No line and no space: a note in the trash, or a database behind.
        case none
    }

    public func tagLine(noteId: LowercaseUUID) -> TagLine {
        guard !isRetired, !session.isClosed, session.databaseBehind == nil else { return .none }
        if offersActions(noteId: noteId) { return .shown }
        return session.storedNote(noteId) == nil ? .emptySpace : .none
    }

    @discardableResult
    public func setPinned(_ note: LibraryNote, _ pinned: Bool) -> Bool {
        guard Self.offersActions(for: note) else { return false }
        return setPinned(noteId: note.id, pinned: pinned)
    }

    /// From the note screen, whose note opened, so it is not locked.
    @discardableResult
    public func setPinned(noteId: LowercaseUUID, pinned: Bool) -> Bool {
        change { try $0.setPinned(noteId: noteId, pinned: pinned, at: self.now()) }
    }

    @discardableResult
    public func moveToTrash(_ note: LibraryNote) -> Bool {
        guard Self.offersActions(for: note) else { return false }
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
        guard !isRetired else { return }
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

    /// Pull to refresh in the faded view: one full sync, joined if one runs, then the
    /// trash read again. If the view closed meanwhile, nothing is read: its notes stay
    /// out of memory.
    public func refreshFaded() async {
        await session.syncAndWait()
        guard fadedShown, !isRetired else { return }
        loadFaded()
    }

    /// The faded view closed: its notes leave memory.
    public func closeFaded() {
        fadedShown = false
        faded = .idle
    }

    @discardableResult
    public func restore(_ note: FadedNote) -> Bool {
        restore(noteId: note.id)
    }

    /// From the note screen of a note moved to Faded notes on another device.
    @discardableResult
    public func restore(noteId: LowercaseUUID) -> Bool {
        let restored = change { try $0.restoreFromTrash(noteId: noteId, at: self.now()) }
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

    /// What "Delete all" would delete now: the notes the faded view shows, not in
    /// conflict. The view takes this when "Delete all" is tapped, shows its count in the
    /// question, and passes the same ids to `deleteAllFaded`.
    public var deleteAllCandidates: [LowercaseUUID] {
        guard case .loaded(let notes) = faded else { return [] }
        return notes.filter { $0.note.syncState != .conflict }.map(\.id)
    }

    /// "Delete all", for exactly the notes the reader was asked about. A note trashed
    /// since then stays; one restored or in conflict since then is skipped by the store.
    @discardableResult
    public func deleteAllFaded(_ ids: [LowercaseUUID]) -> Int {
        guard !isRetired, !ids.isEmpty else { return 0 }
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
        _ = session.revision
        guard !isRetired, !session.isClosed else { return [] }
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
        guard !isRetired else { return .failure(.notSaved) }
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
        guard !isRetired, let id = LowercaseUUID(tag.id) else { return .failure(.notSaved) }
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
        guard !isRetired else { return false }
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
        guard !isRetired else { return }
        noticeCount += 1
        notice = Notice(id: noticeCount, text: text, undo: undo)
    }
}
