import Foundation
import Observation

/// The open vault's key and its user, as the autosaver reads them at save time.
public struct HeldKeys {
    public let keys: MasterKey
    public let userId: LowercaseUUID

    public init(keys: MasterKey, userId: LowercaseUUID) {
        self.keys = keys
        self.userId = userId
    }
}

extension VaultKeyHolder {
    /// The held key and user, or nil when locked or signed out.
    public var heldKeys: HeldKeys? {
        guard let keys, let userId else { return nil }
        return HeldKeys(keys: keys, userId: userId)
    }
}

/// A timer the autosaver can cancel. Tests drive their own.
@MainActor
public protocol AutosaveTimer: AnyObject {
    func cancel()
}

/// Runs an action after a delay on the main actor.
@MainActor
public protocol AutosaveScheduler {
    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> any AutosaveTimer
}

/// The real scheduler: a task that sleeps.
public struct TaskAutosaveScheduler: AutosaveScheduler {
    public init() {}

    public func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> any AutosaveTimer {
        let timer = TaskTimer()
        timer.task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            action()
        }
        return timer
    }

    private final class TaskTimer: AutosaveTimer {
        var task: Task<Void, Never>?
        func cancel() { task?.cancel() }
    }
}

/// Saves one open note: debounced after edits, and flushed when the editor closes, when
/// the app goes to the background, and before a lock clears the keys.
///
/// It is bound to one note for its whole life. Text typed into this editor is saved to
/// this note's id and no other, whatever note is on screen when the save runs.
///
/// Saves are synchronous on the main actor: validate, encrypt, then one store
/// transaction. Lock and sign-out clear the keys on the main actor too, so a save never
/// runs half before and half after a wipe. A save that finds the key wiped fails with
/// `.locked` before anything is written, and the words stay on screen.
///
/// Web reference: the autosave in `src/components/Editor.tsx`.
@MainActor
@Observable
public final class NoteAutosaver {
    /// The save state the web shows. Never "Synced": nothing uploads yet.
    public enum State: Equatable, Sendable {
        /// Nothing saved since the editor opened.
        case idle
        case saving
        /// Written to the local store and queued. Not uploaded.
        case savedLocally
        /// Not saved. The words are still on screen; `retry()` tries again.
        case failed(NoteAutosaverFailure)
    }

    /// Why a save was asked for. The flush reasons apply the web's leave rule.
    public enum Reason: Sendable {
        case debounce
        case checkpoint
        /// The editor is closing (switch note, Back).
        case close
        /// The app is going to the background.
        case background
        /// A lock, auto-lock or sign-out is about to clear the keys.
        case lock
        /// The user asked to retry a failed save.
        case retry

        /// The web's unmount save never writes a blank draft over a note that had words
        /// (`Editor.tsx`, "An empty draft never replaces words on the way out").
        /// iOS applies the same rule to the background and lock flushes as well.
        var isLeaving: Bool {
            switch self {
            case .close, .background, .lock: true
            case .debounce, .checkpoint, .retry: false
            }
        }
    }

    /// 800 ms after the last edit, as the web (`Editor.tsx`, the debounced auto-save
    /// effect: `setTimeout(() => performSave(), 800)`).
    public static let debounceDelay: Duration = .milliseconds(800)
    /// While edits keep coming, a save at least every 10 seconds, as the web's
    /// checkpoint (`Editor.tsx`: `setInterval(() => checkpoint(), 10_000)`).
    public static let checkpointInterval: Duration = .seconds(10)

    public private(set) var state: State = .idle
    /// How many saves reached the store. For the debug screen and tests.
    public private(set) var writeCount = 0

    /// The title to save with the body, as typed in the title field (167-5).
    /// Compared by bytes: a composed and a decomposed é are different titles.
    public var title: String {
        didSet { if !isAdopting, !Self.sameBytes(title, oldValue) { editorDidChange() } }
    }

    public let note: NoteForEditing

    @ObservationIgnored private let session: EditorSession
    @ObservationIgnored private let store: any NoteWriteStore
    @ObservationIgnored private let keys: @MainActor () -> HeldKeys?
    @ObservationIgnored private let scheduler: any AutosaveScheduler
    @ObservationIgnored private let now: () -> Date

    /// What the store holds for this note now: the last saved title as typed, and body.
    @ObservationIgnored private var committedTitle: String
    @ObservationIgnored private var committedHTML: String
    /// A save taken from the editor that has not reached the store. Kept across a
    /// failure, because `takeSave()` has already moved the editor's baseline: dropping it
    /// would make the words look saved.
    @ObservationIgnored private var pending: (title: String, html: String)?
    @ObservationIgnored private var isNew: Bool
    @ObservationIgnored private var debounceTimer: (any AutosaveTimer)?
    @ObservationIgnored private var checkpointTimer: (any AutosaveTimer)?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var isAdopting = false

    public init(
        note: NoteForEditing,
        session: EditorSession,
        store: any NoteWriteStore,
        keys: @escaping @MainActor () -> HeldKeys?,
        scheduler: any AutosaveScheduler = TaskAutosaveScheduler(),
        now: @escaping () -> Date = Date.init
    ) {
        self.note = note
        self.session = session
        self.store = store
        self.keys = keys
        self.scheduler = scheduler
        self.now = now
        title = note.title
        committedTitle = note.title
        committedHTML = note.note.storedHTML
        isNew = note.isNew
    }

    /// True while the screen holds words the store does not.
    public var holdsUnsavedWords: Bool {
        pending != nil || session.isChanged || !Self.sameBytes(title, committedTitle)
    }

    /// The body a save now would write: the editor's document when it changed, else a
    /// held save's body, else the stored one. Reads only; moves no baseline.
    var currentHTML: String {
        session.isChanged ? NoteHTMLSerializer.serializeForSave(session.document) : (pending?.html ?? committedHTML)
    }

    private static func sameBytes(_ left: String, _ right: String) -> Bool {
        left.utf8.elementsEqual(right.utf8)
    }

    /// Call after every committed edit (`NoteEditorController.onEdit`).
    public func editorDidChange() {
        guard !isClosed else { return }
        debounceTimer?.cancel()
        debounceTimer = scheduler.schedule(after: Self.debounceDelay) { [weak self] in
            self?.debounceTimer = nil
            self?.save(.debounce)
        }
        if checkpointTimer == nil {
            checkpointTimer = scheduler.schedule(after: Self.checkpointInterval) { [weak self] in
                self?.checkpointTimer = nil
                self?.save(.checkpoint)
            }
        }
    }

    /// Saves now, for one of the flush reasons. Returns false when words are left
    /// unsaved.
    @discardableResult
    public func flush(_ reason: Reason) -> Bool {
        cancelTimers()
        return save(reason)
    }

    /// Tries a failed save again. Writes once: a save that already succeeded is not
    /// written a second time.
    @discardableResult
    public func retry() -> Bool {
        flush(.retry)
    }

    /// The editor is closing. Flushes, then ignores any later edit.
    @discardableResult
    public func close() -> Bool {
        let saved = flush(.close)
        isClosed = true
        return saved
    }

    /// Another device's newer copy of this note arrived by sync, and the screen held no
    /// unsaved words, so the editor showed it (`NoteEditorController.replaceDocument`).
    /// This moves the save baseline to that copy, so the next save compares against it
    /// and not the old words (168-5).
    ///
    /// Refused, changing nothing, while the screen holds words the store does not: those
    /// are never replaced. Check `holdsUnsavedWords` before replacing the document; this
    /// checks the title and any held save again.
    @discardableResult
    public func adoptOutsideVersion(title newTitle: String, html: String) -> Bool {
        guard !isClosed, pending == nil, !session.isChanged, Self.sameBytes(title, committedTitle) else { return false }
        cancelTimers()
        committedTitle = newTitle
        committedHTML = html
        isAdopting = true
        title = newTitle
        isAdopting = false
        if case .failed = state { state = .idle }
        return true
    }

    // MARK: Saving

    @discardableResult
    private func save(_ reason: Reason) -> Bool {
        let bodyChanged = session.isChanged
        guard bodyChanged || pending != nil || !Self.sameBytes(title, committedTitle) else {
            // Nothing to write, so nothing is unsaved. A failure shown earlier is now
            // untrue (the web's `nothingToSave`).
            if case .failed = state { state = .idle }
            return true
        }

        if reason.isLeaving {
            let draftHTML = bodyChanged
                ? NoteHTMLSerializer.serializeForSave(session.document)
                : (pending?.html ?? committedHTML)
            if NoteSavePipeline.isBlank(title: title, html: draftHTML),
               !NoteSavePipeline.isBlank(title: committedTitle, html: committedHTML) {
                return true
            }
        }

        if bodyChanged, let html = session.takeSave() {
            pending = (title, html)
        } else if pending == nil {
            pending = (title, committedHTML)
        } else {
            pending?.title = title
        }
        guard let draft = pending else { return true }

        guard let held = keys() else {
            state = .failed(.locked)
            return false
        }
        guard store.userId == note.userId else {
            state = .failed(.wrongStore)
            return false
        }

        state = .saving
        let write: NoteWrite
        do {
            let target = NoteForEditing(noteId: note.noteId, userId: note.userId, title: committedTitle, note: note.note, isNew: isNew)
            write = try NoteSavePipeline.prepare(title: draft.title, html: draft.html, for: target, keys: held.keys, keysUserId: held.userId, now: now())
        } catch {
            state = .failed(NoteAutosaverFailure(error))
            return false
        }
        do {
            try store.apply(write)
        } catch {
            state = .failed(.writeFailed)
            return false
        }
        writeCount += 1
        committedTitle = draft.title
        committedHTML = draft.html
        pending = nil
        isNew = false
        state = .savedLocally
        return true
    }

    private func cancelTimers() {
        debounceTimer?.cancel()
        debounceTimer = nil
        checkpointTimer?.cancel()
        checkpointTimer = nil
    }
}

/// Why the last save failed, for the UI. 167-5 shows Retry and Copy for each.
public enum NoteAutosaverFailure: Equatable, Sendable {
    /// Locked, auto-locked or signed out before the save could encrypt.
    case locked
    case titleTooLong
    case contentTooLong
    /// The store is another user's.
    case wrongStore
    /// The database refused the write (disk full, an I/O error, a refused write).
    case writeFailed

    init(_ error: NoteSaveError) {
        switch error {
        case .locked: self = .locked
        case .titleTooLong: self = .titleTooLong
        case .contentTooLong: self = .contentTooLong
        }
    }
}
