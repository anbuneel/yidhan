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
/// - A note moved to the trash or deleted on another device is closed when its screen
///   holds no unsaved words, as the web leaves an open note that was removed unless it
///   holds an unsaved draft (`onOpenNoteRemoved`). With unsaved words it stays open, and
///   its next save keeps them (172-1).
/// - A trash or delete made on this device saves and closes the screen first
///   (`closeBeforeLocalChange`), so no later save brings the note back (172-1).
/// - A screen that leaves by any path is removed (`remove`).
@MainActor
public final class OpenNoteRegistry<Model: AnyObject> {
    public struct Hooks {
        /// Saves the screen's words now. False when words are left unsaved.
        public var flush: (Model, NoteAutosaver.Reason) -> Bool
        /// Closes the screen: stops its autosaver and leaves.
        public var close: (Model) -> Void
        /// Whether the screen holds words not yet saved (172-1). The default says yes, so
        /// a caller that cannot tell never has a screen closed under it.
        public var holdsUnsavedWords: (Model) -> Bool

        public init(
            flush: @escaping (Model, NoteAutosaver.Reason) -> Bool,
            close: @escaping (Model) -> Void,
            holdsUnsavedWords: @escaping (Model) -> Bool = { _ in true }
        ) {
            self.flush = flush
            self.close = close
            self.holdsUnsavedWords = holdsUnsavedWords
        }
    }

    public let session: NoteSyncSession
    private let hooks: Hooks
    private var entries: [LowercaseUUID: (model: Model, store: EditorNoteStore)] = [:]
    private var observation: KeyClearObservation?
    public private(set) var isRetired = false
    /// Open notes trashed or deleted on another device while their screen held unsaved
    /// words. They stay open for the rest of the visit, saves and all, and the screen
    /// says where the note went. A restore takes a note off this list.
    public private(set) var removedWhileOpen: Set<LowercaseUUID> = []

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
        removedWhileOpen.remove(noteId)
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
        removedWhileOpen = []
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

    /// After the store changed: each open note now in the trash, or gone, is closed and
    /// dropped, as the web leaves an open note removed elsewhere. A screen that holds
    /// unsaved words at that moment stays, and stays for the rest of its visit: a later
    /// save does not let it snap shut under the reader (`removedWhileOpen`). The web
    /// also decides once, at the event. A note never saved has no row yet (`basedOn`
    /// nil) and stays. Returns the ids it closed.
    @discardableResult
    public func settleRemoved() -> [LowercaseUUID] {
        guard !isRetired else { return [] }
        var closed: [LowercaseUUID] = []
        for (noteId, entry) in entries {
            let row = session.storedNote(noteId)
            let removed = row.map { $0.deletedAt != nil } ?? (entry.store.basedOn != nil)
            guard removed else {
                removedWhileOpen.remove(noteId)
                continue
            }
            if removedWhileOpen.contains(noteId) { continue }
            if hooks.holdsUnsavedWords(entry.model) {
                removedWhileOpen.insert(noteId)
                continue
            }
            entries[noteId] = nil
            hooks.close(entry.model)
            closed.append(noteId)
        }
        return closed
    }

    /// Before this device trashes or deletes a note: its open screen, if any, is saved
    /// and closed. False when the save failed with words unsaved: the screen stays open
    /// with its words and the failed-save banner, and the caller must not go on.
    public func closeBeforeLocalChange(_ noteId: LowercaseUUID) -> Bool {
        guard let entry = entries[noteId] else { return true }
        guard hooks.flush(entry.model, .close) else { return false }
        entries[noteId] = nil
        hooks.close(entry.model)
        return true
    }
}
