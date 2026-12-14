import Foundation
import YidhanCore

/// The note screens open for one sync session (168-5), with the rules for when they are
/// saved and when they go. The app's `SyncedNotes` holds one; its `Model` is the note
/// screen's model. The rules live here so `swift test` reaches them.
///
/// - When the vault key clears (lock, auto-lock, sign-out, a refused session), every
///   open screen is saved with the key still held, then every model is dropped: no
///   decrypted title, body, draft or undo history outlives the unlock. The registry is
///   then retired and opens nothing more.
/// - A note that goes into conflict is saved once into this device's side of the
///   conflict, then its screen is closed and dropped, so an old model is never saved or
///   shown again after the reader chooses. A save that fails keeps the screen open, with
///   its words and the failed-save banner.
/// - A screen that leaves by any path is removed (`remove`).
@MainActor
public final class OpenNoteRegistry<Model: AnyObject> {
    public struct Hooks {
        /// Saves the screen's words now. False when words are left unsaved.
        public var flush: (Model, NoteAutosaver.Reason) -> Bool
        /// Closes the screen: stops its autosaver and leaves.
        public var close: (Model) -> Void

        public init(flush: @escaping (Model, NoteAutosaver.Reason) -> Bool, close: @escaping (Model) -> Void) {
            self.flush = flush
            self.close = close
        }
    }

    public let session: NoteSyncSession
    private let hooks: Hooks
    private var entries: [LowercaseUUID: (model: Model, store: EditorNoteStore)] = [:]
    private var observation: KeyClearObservation?
    public private(set) var isRetired = false

    public init(session: NoteSyncSession, keyHolder: VaultKeyHolder, hooks: Hooks) {
        self.session = session
        self.hooks = hooks
        // Registered after the sync session's own stop: the sync stops first, then the
        // screens save with the key still held, then they are dropped.
        observation = keyHolder.observeWillClear { [weak self] in
            self?.flushAll(.lock)
            self?.retire()
        }
    }

    public var openIds: [LowercaseUUID] { Array(entries.keys) }
    public var count: Int { entries.count }

    public func model(_ noteId: LowercaseUUID) -> Model? { entries[noteId]?.model }
    public func store(_ noteId: LowercaseUUID) -> EditorNoteStore? { entries[noteId]?.store }

    public func add(_ noteId: LowercaseUUID, model: Model, store: EditorNoteStore) {
        guard !isRetired else { return }
        entries[noteId] = (model, store)
    }

    public func remove(_ noteId: LowercaseUUID) {
        entries[noteId] = nil
    }

    /// Saves every open screen. Before the app goes to the background, and at a lock.
    public func flushAll(_ reason: NoteAutosaver.Reason) {
        guard !isRetired, !session.isClosed else { return }
        for entry in entries.values { _ = hooks.flush(entry.model, reason) }
    }

    /// Drops every model and stops watching the key. Nothing opens after this.
    public func retire() {
        observation?.cancel()
        observation = nil
        entries = [:]
        isRetired = true
    }

    /// After the store changed: each open note that is now in conflict is saved once,
    /// then closed and dropped. Returns the ids it closed.
    @discardableResult
    public func settleConflicts() -> [LowercaseUUID] {
        guard !isRetired else { return [] }
        var closed: [LowercaseUUID] = []
        for (noteId, entry) in entries where session.storedNote(noteId)?.syncStatus == "conflict" {
            guard hooks.flush(entry.model, .close) else { continue }
            entries[noteId] = nil
            hooks.close(entry.model)
            closed.append(noteId)
        }
        return closed
    }
}
