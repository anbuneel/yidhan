import SwiftUI
import UIKit
import YidhanCore
import YidhanStore

// The editing half of the library (168-5). It exists only while `NoteSyncHost` holds an
// open sync session, which it opens only for the configured test account
// (`EditingPermission`). Every other account sees the read-only library of 166, with
// the reader and no New note button, exactly as before.

/// `beginBackgroundTask`, for the sync's flush when the app leaves the foreground.
@MainActor
final class UIKitBackgroundTasks: BackgroundTaskRunner {
    func begin(expiration: @escaping @MainActor () -> Void) -> Int? {
        let identifier = UIApplication.shared.beginBackgroundTask(withName: "Yidhan sync") {
            MainActor.assumeIsolated { expiration() }
        }
        return identifier == .invalid ? nil : identifier.rawValue
    }

    func end(_ token: Int) {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: token))
    }
}

/// The open notes of one sync session. The rules (save then drop everything when the
/// key clears; save once then close a note that goes into conflict) are in
/// `OpenNoteRegistry`, where `swift test` reaches them. This adds the note screen's
/// models, and shows another device's newer copy where a screen holds no unsaved words.
@MainActor
@Observable
final class SyncedNotes {
    let session: NoteSyncSession
    @ObservationIgnored private let keyHolder: VaultKeyHolder
    @ObservationIgnored private let registry: OpenNoteRegistry<NoteScreenModel>
    /// Pin, tags, trash and delete (172-1).
    let actions: NoteActions
    /// The library's sync line and "Retry blocked changes".
    let status: SyncStatusModel
    /// Restoring a `.yidhan` backup into this session (173-1).
    let restorer: BackupRestorer

    init(session: NoteSyncSession, keyHolder: VaultKeyHolder) {
        self.session = session
        self.keyHolder = keyHolder
        let registry = OpenNoteRegistry<NoteScreenModel>(session: session, keyHolder: keyHolder, hooks: .init(
            flush: { model, reason in model.flush(reason) },
            close: { model in model.leaveWithoutSaving() },
            holdsUnsavedWords: { model in model.holdsUnsavedOrComposingWords },
            unsavedWords: { model in model.autosaver?.unsavedWords }
        ))
        self.registry = registry
        actions = NoteActions(session: session, keys: { keyHolder.keys }, keyHolder: keyHolder)
        status = SyncStatusModel(session: session)
        restorer = BackupRestorer(session: session, keys: { keyHolder.keys }, keyHolder: keyHolder)
        // A trash made here saves and closes the note's screen first.
        actions.closeOpenNote = { [weak registry] noteId in registry?.closeBeforeLocalChange(noteId) ?? true }
    }

    /// Words kept from a failed lock-time or background save (issue 353).
    var keptDrafts: KeptDraftOffers { registry.keptDrafts }

    /// Restore, on the reader's tap: the kept words go into the open screen as unsaved
    /// words (`KeptDraftViews.swift`).
    @discardableResult
    func restoreDraft(_ noteId: LowercaseUUID, slot: String? = nil) -> KeptDraftOffers.RestoreRefusal? {
        registry.model(noteId)?.commitComposition()
        return registry.restoreDraft(noteId, slot: slot) { model, draft, note in model.restoreKept(title: draft.title, note: note) }
    }

    /// True once the key cleared: every model is gone and nothing opens.
    var isRetired: Bool { registry.isRetired }

    func retire() {
        registry.retire()
        actions.retire()
        status.retire()
        restorer.retire()
    }

    /// The open note was trashed or deleted on another device while its screen held
    /// unsaved words; the screen stays open (`OpenNoteRegistry.removedWhileOpen`).
    func removedElsewhere(_ noteId: LowercaseUUID) -> Bool {
        registry.removedWhileOpen.contains(noteId)
    }

    /// Saves every open note now. Called before the app goes to the background, so the
    /// background push carries the newest words.
    func flushAll(_ reason: NoteAutosaver.Reason) { registry.flushAll(reason) }

    /// A new note, opened at once. Nil when editing is off (database behind).
    func newNote() -> LowercaseUUID? {
        guard !registry.isRetired, keyHolder.keys != nil, let made = session.newNote() else { return nil }
        guard case .editable(let note) = made.opening else { return nil }
        registry.add(note.noteId, model: makeModel(made.opening, store: made.store), store: made.store)
        return note.noteId
    }

    /// The model for a note: the one already open, or a fresh one from the store. Nil
    /// when the note is gone, no key is held, or the key cleared.
    func model(for noteId: LowercaseUUID) -> NoteScreenModel? {
        if let model = registry.model(noteId) { return model }
        guard !registry.isRetired, let keys = keyHolder.keys,
              let opened = session.openNote(noteId, keys: keys) ?? keptNewNote(noteId) else { return nil }
        let model = makeModel(opened.opening, store: opened.store)
        registry.add(noteId, model: model, store: opened.store)
        return model
    }

    func closed(_ noteId: LowercaseUUID) { registry.remove(noteId) }

    /// A never-saved note that has kept words opens empty, under its own id, with the
    /// offer to restore them.
    private func keptNewNote(_ noteId: LowercaseUUID) -> (opening: NoteScreenOpening, store: EditorNoteStore)? {
        guard registry.keptDrafts.standing(noteId) == .newNote else { return nil }
        return session.openKeptNewNote(noteId)
    }

    /// Whether the note screen shows "Share as letter": this session has a letter
    /// gateway and the build a valid letter host.
    var sharesLetters: Bool { !registry.isRetired && letterEntry != nil }

    private var letterEntry: LetterEntry? { session.letterEntry(infoDictionary: Bundle.main.infoDictionary) }

    /// The "Share as letter" sheet for a note (172-3). Nil when `sharesLetters` is false.
    /// The letter is made only from the stored version the open screen is based on.
    func letterSheet(for noteId: LowercaseUUID) -> LetterSheetModel? {
        guard !registry.isRetired, let entry = letterEntry else { return nil }
        let session = session, keyHolder = keyHolder, registry = registry
        return LetterSheetModel(
            noteId: noteId,
            server: entry.server,
            origin: entry.origin,
            source: {
                let unsaved = registry.model(noteId)?.autosaver?.holdsUnsavedWords ?? false
                return session.letterSource(noteId, keys: keyHolder.keys, keysUserId: keyHolder.userId, editor: registry.store(noteId), editorHoldsUnsavedWords: unsaved)
            },
            keyHolder: keyHolder,
            isOffline: { session.networkOffline },
            clientVersionGate: session.clientVersionGate,
            recheckClientVersion: { await session.refreshClientVersion() }
        )
    }

    func isConflict(_ noteId: LowercaseUUID) -> Bool {
        session.storedNote(noteId)?.syncStatus == "conflict"
    }

    /// After the store changed: close notes that went into conflict, show another
    /// device's newer copy where the screen holds no unsaved words, and move each status
    /// line to "Synced" once the server confirmed.
    func storeChanged() {
        registry.settleConflicts()
        // Trashed or deleted on another device: close the screen, as the web does,
        // unless it holds unsaved words.
        registry.settleRemoved()
        actions.storeChanged()
        guard let keys = keyHolder.keys else { return }
        for noteId in registry.openIds {
            guard let model = registry.model(noteId), let store = registry.store(noteId) else { continue }
            if let controller = model.controller, let saver = model.autosaver, !saver.holdsUnsavedWords,
               let newer = session.newerCopy(of: noteId, basedOn: store.basedOn, keys: keys) {
                model.commitComposition()
                // Checked again after the composition commit: a word being composed is
                // an unsaved word.
                if !saver.holdsUnsavedWords {
                    controller.replaceDocument(with: newer.note.note)
                    if saver.adoptOutsideVersion(title: newer.note.title, html: newer.note.note.storedHTML) {
                        model.titleView.text = newer.note.title
                        // Undo must not bring back the replaced title.
                        model.titleView.undoManager?.removeAllActions()
                        store.adopt(contentHash: newer.contentHash)
                    }
                }
            }
            model.serverConfirmed = session.isConfirmed(noteId, contentHash: store.basedOn)
        }
    }

    private func makeModel(_ opening: NoteScreenOpening, store: EditorNoteStore) -> NoteScreenModel {
        let keyHolder = keyHolder
        return NoteScreenModel(opening: opening) { note, session in
            NoteAutosaver(note: note, session: session, store: store, keys: { keyHolder.heldKeys })
        }
    }
}

extension NoteScreenModel {
    /// Unsaved words, counting a word still being composed. The document leaves marked
    /// text out, so the autosaver alone would call a composing screen clean.
    var holdsUnsavedOrComposingWords: Bool {
        guard let saver = autosaver else { return false }
        if titleView.markedTextRange != nil || controller?.textView.markedTextRange != nil { return true }
        return saver.holdsUnsavedWords
    }
}

/// Where a library row leads for the test account: the conflict screen when the note
/// has two versions, otherwise the note screen. A locked note never gets here: its row
/// is not a link, and the store opens it `.locked` if it ever did.
struct SyncedNoteDestination: View {
    let notes: SyncedNotes
    let noteId: LowercaseUUID
    let keys: () -> MasterKey?

    var body: some View {
        if notes.isConflict(noteId) {
            SyncedConflictView(notes: notes, noteId: noteId, keys: keys)
        } else if let model = notes.model(for: noteId) {
            SyncedNoteView(notes: notes, noteId: noteId, model: model)
        } else {
            ReaderScreen(note: nil)
        }
    }
}

private struct SyncedNoteView: View {
    let notes: SyncedNotes
    let noteId: LowercaseUUID
    @Bindable var model: NoteScreenModel
    @Environment(\.dismiss) private var dismiss
    @State private var letter: LetterSheetModel?
    @State private var pickingTags = false
    @State private var sharing: ShareRequest?

    var body: some View {
        // Read so a pin or tag change made anywhere redraws the menu and the tag line.
        let _ = notes.session.revision
        let editable = model.autosaver != nil
        NoteScreen(model: model) { if editable { tagLine } }
            .navigationBarBackButtonHidden(editable)
            .toolbar {
                if editable {
                    ToolbarItem(placement: .topBarLeading) {
                        // Closing saves first; a failed save asks before it leaves.
                        // Written out: a `Label` here loses its word once the bar's middle
                        // holds the save status.
                        Button { model.requestClose() } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.backward")
                                Text(LibraryCopy.title)
                            }
                            .fixedSize()
                        }
                        .accessibilityLabel(LibraryCopy.title)
                        .accessibilityIdentifier("note-close")
                    }
                    ToolbarItem(placement: .principal) { NoteSaveStatus(model: model) }
                    if notes.session.databaseBehind == nil, notes.actions.offersActions(noteId: noteId) {
                        ToolbarItem(placement: .topBarTrailing) {
                            NoteActionsMenu(
                                actions: notes.actions,
                                noteId: noteId,
                                pinned: notes.session.storedNote(noteId)?.pinned ?? false,
                                onTags: { pickingTags = true }
                            )
                        }
                    }
                }
                if !notes.isRetired, model.offersCopies {
                    ToolbarItem(placement: .topBarTrailing) {
                        NoteShareMenu(model: model, onLetter: letterAction) { sharing = $0 }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if editable, notes.removedElsewhere(noteId) {
                    RemovedElsewhereBanner(
                        inTrash: notes.session.storedNote(noteId)?.deletedAt != nil,
                        onRestore: { notes.actions.restore(noteId: noteId) }
                    )
                }
            }
            .keptDraftOffer(notes: notes, noteId: noteId)
            // A lock or a close takes the share sheet or print panel with it, even if
            // this view is still on its way out.
            .background(ShareSheet(request: notes.isRetired || model.isClosed ? nil : sharing) { sharing = nil })
            .sheet(isPresented: $pickingTags) { TagPickerSheet(actions: notes.actions, noteId: noteId).privacyCover() }
            .sheet(item: $letter) { sheet in
                // The root view's cover does not reach a sheet. The link's key is on
                // screen here, so the App Switcher snapshot must not show it.
                LetterSheet(model: sheet, revision: notes.session.revision) { letter = nil }
                    .privacyCover()
            }
            // Lock, auto-lock and sign-out close the model: the sheet goes with it.
            .onChange(of: letter?.isClosed) { _, closed in if closed == true { letter = nil } }
            .onAppear {
                model.onClose = { [notes, noteId] in
                    notes.closed(noteId)
                    dismiss()
                }
                notes.storeChanged()
            }
            .onChange(of: notes.session.revision) { notes.storeChanged() }
            // A read-only or locked note leaves by the system Back, which calls no close:
            // drop its model here, so a later open reads the stored copy again.
            .onDisappear { if model.autosaver == nil { notes.closed(noteId) } }
    }

    @ViewBuilder private var tagLine: some View {
        if !notes.removedElsewhere(noteId) {
            switch notes.actions.tagLine(noteId: noteId) {
            case .shown: NoteTagLine(tags: notes.actions.tags(ofNote: noteId)) { pickingTags = true }
            // Hidden: nothing to see or tap, and VoiceOver does not find it.
            case .emptySpace: NoteTagLine(tags: [], onTap: {}).hidden()
            case .none: EmptyView()
            }
        }
    }

    /// No letter for a read-only note, nor over a note trashed or deleted on another
    /// device (172-1's banner). A copy of the words on screen is still fine there.
    private var letterAction: (() -> Void)? {
        guard model.autosaver != nil, notes.sharesLetters, !notes.removedElsewhere(noteId) else { return nil }
        return { shareLetter() }
    }

    /// 172-3. Saves the words on screen first; the sheet waits for them to sync before it
    /// shares.
    private func shareLetter() {
        // A failed save keeps its banner with Retry and Copy, and no sheet opens: the
        // stored version is not the words on screen.
        guard model.flush(.checkpoint) else { return }
        letter = notes.letterSheet(for: noteId)
    }
}

/// The conflict screen for one note, with the 168-4 token rule: when the conflict
/// changed since the preview was shown, a fresh preview replaces it.
private struct SyncedConflictView: View {
    let notes: SyncedNotes
    let noteId: LowercaseUUID
    let keys: () -> MasterKey?
    @State private var preview: NoteConflictPreview?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let preview {
                ConflictScreen(preview: preview, onResolve: resolve, onDismiss: { dismiss() })
            } else {
                LibraryLoadingView()
            }
        }
        .task { reload() }
    }

    private func reload() {
        guard let keys = keys() else { return }
        preview = try? notes.session.conflictPreview(noteId: noteId, keys: keys)
        if preview == nil { dismiss() }
    }

    private func resolve(_ choice: NoteConflictChoice, _ token: NoteConflictToken) async throws {
        guard let keys = keys() else { throw ConflictResolveError.stopped }
        do {
            try await notes.session.resolveConflict(noteId: noteId, choice: choice, expected: token, keys: keys)
        } catch ConflictResolveError.conflictChanged {
            reload()
            throw ConflictResolveError.conflictChanged
        }
    }
}

/// The web's database-pending notice, as a banner over the library.
struct DatabaseBehindBanner: View {
    let applied: Int
    let required: Int
    let onCheckAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: SyncCopy.databaseBehindTitle)
                .font(LibraryFonts.rowTitle)
                .foregroundStyle(Theme.textPrimary)
            Text(verbatim: SyncCopy.databaseBehindBody)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(SyncCopy.checkAgain, action: onCheckAgain)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.accentText)
                    .underline()
                Spacer()
                Text(verbatim: SyncCopy.databaseVersions(applied: applied, required: required))
                    .font(LibraryFonts.tag)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(16)
        .background(Theme.bgSecondary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("database-behind")
    }
}

/// Non-blocking banner over the library when this iOS build is older than `min_ios_version`.
/// Local reads, search, local saves, pulls, export, Stop sharing and account deletion stay open.
struct ClientUpdateBanner: View {
    let client: Int
    let minimum: Int
    let isChecking: Bool
    let onCheckAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: SyncCopy.clientOutdatedTitle)
                .font(LibraryFonts.rowTitle)
                .foregroundStyle(Theme.textPrimary)
            Text(verbatim: SyncCopy.clientOutdatedBody)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(isChecking ? SyncCopy.checking : SyncCopy.checkAgain, action: onCheckAgain)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.accentText)
                    .underline()
                    .disabled(isChecking)
                Spacer()
                Text(verbatim: SyncCopy.clientVersions(current: client, minimum: minimum))
                    .font(LibraryFonts.tag)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(16)
        .background(Theme.bgSecondary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("client-outdated")
    }
}

/// What the library needs for the test account. Nil for every other account.
struct LibrarySyncActions {
    let onNewNote: () -> LowercaseUUID?
    let destination: (LowercaseUUID) -> AnyView
    let databaseBehind: (applied: Int, required: Int)?
    let onCheckAgain: () -> Void
    /// Non-nil when this build is below `min_ios_version`. Local saves and pulls keep working.
    var clientOutdated: (client: Int, min: Int)? = nil
    var isCheckingClientVersion = false
    var onCheckClientVersion: () -> Void = {}
    /// Pin, tags, trash and delete (172-1). Nil while the database is behind: no write.
    var actions: NoteActions? = nil
    /// The sync line. Shown while the database is behind too: it says why a retry waits.
    var status: SyncStatusModel? = nil
    /// Words kept from a failed lock-time save (issue 353).
    var keptDrafts: KeptDraftOffers? = nil
}
