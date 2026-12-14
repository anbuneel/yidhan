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
/// - A lock-time or background save that fails keeps the screen's words as a sealed
///   draft before the key is wiped (issue 353, `KeptDrafts`). A draft that cannot be
///   written never stops the lock: the loss is recorded instead. A draft is offered after
///   the next unlock (`keptDrafts`) and applied only by `restoreDraft`, on a tap.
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
        /// The screen's unsaved words, as the editor holds them, for a kept draft
        /// (issue 353). Nil when it holds none. A failed flush with no words to give is
        /// recorded as a loss.
        public var unsavedWords: (Model) -> (title: String, html: String)?

        public init(
            flush: @escaping (Model, NoteAutosaver.Reason) -> Bool,
            close: @escaping (Model) -> Void,
            holdsUnsavedWords: @escaping (Model) -> Bool = { _ in true },
            unsavedWords: @escaping (Model) -> (title: String, html: String)? = { _ in nil }
        ) {
            self.flush = flush
            self.close = close
            self.holdsUnsavedWords = holdsUnsavedWords
            self.unsavedWords = unsavedWords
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
    /// The kept drafts of this user, offered after the unlock (issue 353).
    public let keptDrafts: KeptDraftOffers
    private weak var keyHolder: VaultKeyHolder?
    private let now: () -> Date
    /// The draft file whose words each open screen holds: written by its failed
    /// background save, or restored into it. Only that file is ever replaced or deleted
    /// for the screen; any other draft of the note is the reader's to restore or discard.
    private var ownedDrafts: [LowercaseUUID: String] = [:]

    public init(session: NoteSyncSession, keyHolder: VaultKeyHolder, hooks: Hooks, drafts: KeptDrafts? = nil, now: @escaping () -> Date = Date.init) {
        self.session = session
        self.hooks = hooks
        self.keyHolder = keyHolder
        self.now = now
        keptDrafts = KeptDraftOffers(session: session, drafts: drafts ?? KeptDrafts(for: session.store), keyHolder: keyHolder)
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
        // A save of this screen that reaches the store makes a kept draft of its words
        // needless (issue 353).
        store.onSaved = { [weak self, weak store] in
            guard let self, let store, self.entries[noteId]?.store === store else { return }
            self.screenSaved(noteId)
        }
    }

    public func remove(_ noteId: LowercaseUUID) {
        entries[noteId]?.store.onSaved = nil
        entries[noteId] = nil
        removedWhileOpen.remove(noteId)
        leftScreen(noteId)
    }

    private func leftScreen(_ noteId: LowercaseUUID) {
        if let slot = ownedDrafts.removeValue(forKey: noteId) { keptDrafts.leftScreen(slot: slot) }
    }

    /// Saves every open screen. Before the app goes to the background, and at a lock.
    /// A save that fails there keeps the screen's words as a sealed draft (issue 353),
    /// with the key still held. At the background the words also stay on screen, and a
    /// later save of that screen deletes the draft.
    public func flushAll(_ reason: NoteAutosaver.Reason) {
        guard !isRetired, !session.isClosed else { return }
        for (noteId, entry) in entries {
            guard !hooks.flush(entry.model, reason) else { continue }
            if reason == .lock || reason == .background { keepDraft(noteId, entry) }
        }
    }

    /// Writes the screen's unsaved words as a kept draft. Never throws and never stops
    /// the lock: a draft that cannot be written is recorded as a loss.
    private func keepDraft(_ noteId: LowercaseUUID, _ entry: (model: Model, store: EditorNoteStore)) {
        let drafts = keptDrafts.drafts
        guard let words = hooks.unsavedWords(entry.model), let held = keyHolder?.heldKeys, held.userId == session.userId else {
            drafts.recordLoss()
            return
        }
        let draft = KeptDraft(
            noteId: noteId, title: words.title, html: words.html, basedOn: entry.store.basedOn,
            keptAt: Int64((now().timeIntervalSince1970 * 1000).rounded(.down))
        )
        do {
            let slot = try drafts.write(draft, keys: held, replacing: ownedDrafts[noteId])
            ownedDrafts[noteId] = slot
            keptDrafts.markOnScreen(slot: slot)
        } catch {
            drafts.recordLoss()
        }
    }

    private func screenSaved(_ noteId: LowercaseUUID) {
        guard let slot = ownedDrafts.removeValue(forKey: noteId) else { return }
        keptDrafts.deleted(slot: slot)
    }

    /// Puts a kept draft into its note's open screen, as unsaved words: only on the
    /// reader's tap. `slot` is the draft the reader is looking at; nil takes the one the
    /// screen offers. `apply` loads the body and sets the title, and says whether it
    /// did. The screen's save base becomes the version the draft was based on, so the
    /// normal save records a conflict rather than write over a newer copy from another
    /// device. The draft file stays until those words are saved; if the store already
    /// holds them, it goes at once and the base is left alone. Returns why it did
    /// nothing, or nil.
    @discardableResult
    public func restoreDraft(_ noteId: LowercaseUUID, slot: String? = nil, apply: (Model, KeptDraft, EditableNote) -> Bool) -> KeptDraftOffers.RestoreRefusal? {
        guard !isRetired, let entry = entries[noteId] else { return .notOffered }
        let decision = keptDrafts.restorable(noteId, slot: slot, screenHoldsUnsavedWords: hooks.holdsUnsavedWords(entry.model))
        switch decision {
        case .failure(let refusal):
            return refusal
        case .success(let restore):
            let previousBase = entry.store.basedOn
            // A never-saved note's screen has no base: its first save creates the row.
            // A screen with no base never takes a draft that has one.
            if let base = restore.draft.basedOn {
                guard previousBase != nil else { return .notApplied }
                entry.store.adopt(contentHash: base)
            }
            guard apply(entry.model, restore.draft, restore.note) else {
                if let previousBase { entry.store.adopt(contentHash: previousBase) }
                return .notApplied
            }
            // A draft the screen held before (its own failed background save) stays a
            // file of its own, offered again; the screen now holds the restored one.
            leftScreen(noteId)
            ownedDrafts[noteId] = restore.slot
            keptDrafts.markOnScreen(slot: restore.slot)
            let saved = hooks.flush(entry.model, .checkpoint)
            // Saved with nothing to write: the store already holds these words. The
            // draft is needless, and the screen's base is the stored version again.
            if saved, ownedDrafts[noteId] == restore.slot, !hooks.holdsUnsavedWords(entry.model) {
                if let previousBase { entry.store.adopt(contentHash: previousBase) }
                ownedDrafts[noteId] = nil
                keptDrafts.deleted(slot: restore.slot)
            }
            return nil
        }
    }

    /// Drops every model and stops watching the key. Nothing opens after this.
    public func retire() {
        observation?.cancel()
        observation = nil
        for entry in entries.values { entry.store.onSaved = nil }
        entries = [:]
        ownedDrafts = [:]
        removedWhileOpen = []
        keptDrafts.retire()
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
            leftScreen(noteId)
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
            leftScreen(noteId)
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
        leftScreen(noteId)
        return true
    }
}
