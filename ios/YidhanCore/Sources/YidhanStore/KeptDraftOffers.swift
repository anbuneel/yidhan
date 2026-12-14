import Foundation
import Observation
import YidhanCore

/// The kept drafts offered after an unlock (issue 353): the library's notice and the
/// note screen's offer read this.
///
/// Nothing is applied by itself. A draft goes into an editor only when the reader taps
/// Restore (`OpenNoteRegistry.restoreDraft`), and then only as unsaved words that go
/// through the normal save and its conflict check. Copy and Discard always work, for a
/// note that is gone, in the trash, in conflict or locked too.
///
/// The decrypted drafts are held only while the key is: `retire()` drops them when the
/// key clears, with the open screens.
@MainActor
@Observable
public final class KeptDraftOffers {
    public typealias Standing = KeptDraftStanding

    public enum RestoreRefusal: Error, Equatable, Sendable {
        case notRestorable(Standing)
        /// The screen holds words not yet saved. A draft never replaces them.
        case unsavedWordsOnScreen
        /// No such draft, or no such screen.
        case notOffered
        /// The screen could not take the words. Nothing changed.
        case notApplied
    }

    public struct Offer: Identifiable, Equatable, Sendable {
        /// The file: the note id, or `<noteId>.<n>` for a second draft of one note.
        public let slot: String
        public let noteId: LowercaseUUID
        /// Nil when the file does not open with this key.
        public let draft: KeptDraft?
        public var id: String { slot }
    }

    /// The drafts to offer: every kept draft but those whose words a screen already
    /// shows (`onScreen`).
    public var offers: [Offer] { isRetired ? [] : all.filter { !onScreen.contains($0.slot) } }
    /// Words from an earlier session could not be kept. Shown until dismissed.
    public private(set) var wordsWereLost = false
    public private(set) var isRetired = false

    @ObservationIgnored public let drafts: KeptDrafts
    @ObservationIgnored private let session: NoteSyncSession
    @ObservationIgnored private weak var keyHolder: VaultKeyHolder?
    private var all: [Offer] = []
    /// Drafts whose words are on an open screen: written there at a failed background
    /// save, or restored. Not offered again while that screen is open.
    private(set) var onScreen: Set<String> = []
    /// The draft the reader chose for each note from the Review sheet, by slot. The note
    /// screen offers that one first.
    private var chosen: [LowercaseUUID: String] = [:]

    init(session: NoteSyncSession, drafts: KeptDrafts, keyHolder: VaultKeyHolder) {
        self.session = session
        self.drafts = drafts
        self.keyHolder = keyHolder
        reload()
    }

    /// Reads the folder again, with the held key.
    public func reload() {
        guard !isRetired, let keys = keyHolder?.keys, keyHolder?.userId == drafts.userId else {
            all = []
            return
        }
        all = drafts.entries(keys: keys).map { entry in
            switch entry {
            case .readable(let draft, let slot): Offer(slot: slot, noteId: draft.noteId, draft: draft)
            case .unreadable(let noteId, let slot): Offer(slot: slot, noteId: noteId, draft: nil)
            }
        }
        chosen = chosen.filter { noteId, slot in all.contains { $0.slot == slot && $0.noteId == noteId } }
        wordsWereLost = drafts.wordsWereLost
    }

    /// The draft of a note to offer on its screen: the one the reader chose in the
    /// Review sheet, else the newest that no screen holds.
    public func offer(for noteId: LowercaseUUID) -> Offer? {
        let open = offers
        if let slot = chosen[noteId], let offer = open.first(where: { $0.slot == slot }) { return offer }
        return open.first { $0.noteId == noteId }
    }

    /// One offered draft, by its file.
    public func offer(slot: String) -> Offer? {
        offers.first { $0.slot == slot }
    }

    /// The reader picked this draft in the Review sheet: its note's screen offers it.
    public func choose(_ offer: Offer) {
        guard !isRetired else { return }
        chosen[offer.noteId] = offer.slot
    }

    /// Where the note of a note's newest offered draft stands now.
    public func standing(_ noteId: LowercaseUUID) -> Standing {
        guard let offer = offer(for: noteId) else { return .unreadable }
        return standing(of: offer)
    }

    /// Where a draft's note stands now.
    public func standing(of offer: Offer) -> Standing {
        let noteId = offer.noteId
        guard !isRetired, let draft = offer.draft, let keys = keyHolder?.keys else { return .unreadable }
        guard case .editable = FidelityGate.open(draft.html) else { return .readOnly }
        guard let row = session.storedNote(noteId) else {
            guard draft.basedOn == nil else { return .gone }
            return session.mayEdit ? .newNote : .editingOff
        }
        // Words kept before the note's first save, and the note has a row now: a save
        // made since. With no base there is nothing to check a restore against, so it
        // would write over that version. Copy and Discard only.
        guard let basedOn = draft.basedOn else { return .changedHere }
        if row.deletedAt != nil { return .inTrash }
        if row.syncStatus == "conflict" { return .inConflict }
        let opening = (try? NoteScreenOpening.open(row.fields, noteId: noteId, userId: session.userId, keys: keys, mayEdit: session.mayEdit)) ?? .locked
        switch opening {
        case .locked:
            return .locked
        case .readOnly(let note):
            return note.why == .editingOff ? .editingOff : .readOnly
        case .editable:
            // Restorable only when the row is the version the draft was based on, or the
            // save will record a conflict: the check covers synced rows only. A version
            // saved on this device since, not yet synced, would be written over.
            if row.contentHash != basedOn, row.syncStatus != "synced" { return .changedHere }
            return .restorable
        }
    }

    /// Whether a draft may go into a screen now, and what it holds.
    func restorable(_ noteId: LowercaseUUID, slot: String?, screenHoldsUnsavedWords: Bool) -> Result<(draft: KeptDraft, note: EditableNote, slot: String), RestoreRefusal> {
        let offer = slot.map { self.offer(slot: $0) } ?? offer(for: noteId)
        guard !isRetired, let offer, offer.noteId == noteId, let draft = offer.draft else {
            return .failure(.notOffered)
        }
        let standing = standing(of: offer)
        guard standing.mayRestore else { return .failure(.notRestorable(standing)) }
        guard !screenHoldsUnsavedWords else { return .failure(.unsavedWordsOnScreen) }
        guard case .editable(let note) = FidelityGate.open(draft.html) else { return .failure(.notRestorable(.readOnly)) }
        return .success((draft, note, offer.slot))
    }

    /// The text Copy puts on the pasteboard: the title, then the body, as the note
    /// screen's Copy writes them. Nil for an unreadable draft.
    public func copyText(_ noteId: LowercaseUUID) -> String? {
        offer(for: noteId).flatMap(copyText(of:))
    }

    public func copyText(of offer: Offer) -> String? {
        guard !isRetired, let draft = offer.draft else { return nil }
        if case .editable(let note) = FidelityGate.open(draft.html) {
            return NoteCopyText.text(title: draft.title, document: note.document)
        }
        return draft.title.isEmpty ? draft.html : draft.title + "\n\n" + draft.html
    }

    /// The reader chose to let these words go. Deletes the one file, nothing else.
    public func discard(_ noteId: LowercaseUUID) {
        if let offer = offer(for: noteId) { discard(offer) }
    }

    /// Deletes this one file, nothing else.
    public func discard(_ offer: Offer) {
        guard !isRetired else { return }
        deleted(slot: offer.slot)
    }

    /// The reader saw the lost-words notice.
    public func dismissLoss() {
        drafts.clearLoss()
        wordsWereLost = false
    }

    // MARK: For the registry

    func markOnScreen(slot: String) {
        onScreen.insert(slot)
        chosen = chosen.filter { $0.value != slot }
    }

    /// The screen left. Its draft, if the file is still there, is offered again.
    func leftScreen(slot: String) {
        guard onScreen.remove(slot) != nil else { return }
        reload()
    }

    func deleted(slot: String) {
        drafts.delete(slot: slot)
        onScreen.remove(slot)
        all.removeAll { $0.slot == slot }
        chosen = chosen.filter { $0.value != slot }
    }

    /// The key is clearing: drop every decrypted draft.
    func retire() {
        isRetired = true
        all = []
        onScreen = []
        chosen = [:]
    }
}

extension NoteSyncSession {
    /// A never-saved note's screen, under the id its kept draft carries, for Restore
    /// (issue 353). Nil when the note has a row, or editing is off.
    public func openKeptNewNote(_ noteId: LowercaseUUID) -> (opening: NoteScreenOpening, store: EditorNoteStore)? {
        guard mayEdit, storedNote(noteId) == nil else { return nil }
        return (.editable(.newNote(noteId: noteId, userId: userId)), EditorNoteStore(session: self, basedOn: nil))
    }
}
