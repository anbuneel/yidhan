import SwiftUI
import UIKit
import YidhanCore
import YidhanStore

// Words kept from a failed lock-time or background save (issue 353): the library's
// notice and review sheet, and the note screen's offer. Nothing here applies a draft
// by itself. Restore runs only on a tap, and then through the normal save.

/// The library's notice: kept words to review, and words that could not be kept.
struct KeptDraftsNotice: View {
    let offers: KeptDraftOffers
    let onOpen: (LowercaseUUID) -> Void
    @State private var reviewing = false

    var body: some View {
        VStack(spacing: 0) {
            if !offers.offers.isEmpty {
                KeptNoticeBanner(
                    title: KeptDraftCopy.noticeTitle,
                    message: KeptDraftCopy.noticeBody(count: Set(offers.offers.map(\.noteId)).count),
                    action: KeptDraftCopy.review,
                    identifier: "kept-drafts-notice"
                ) { reviewing = true }
            }
            if offers.wordsWereLost {
                KeptNoticeBanner(
                    title: KeptDraftCopy.lostTitle,
                    message: KeptDraftCopy.lostBody,
                    action: KeptDraftCopy.lostDismiss,
                    identifier: "kept-drafts-lost"
                ) { offers.dismissLoss() }
            }
        }
        .sheet(isPresented: $reviewing) {
            KeptDraftsSheet(offers: offers) { id in
                reviewing = false
                onOpen(id)
            }
            // The root view's cover does not reach a sheet, and this one shows note text.
            .privacyCover()
        }
    }
}

private struct KeptNoticeBanner: View {
    let title: String
    let message: String
    let action: String
    let identifier: String
    let onAction: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(LibraryFonts.rowTitle)
                .foregroundStyle(Theme.textPrimary)
            Text(verbatim: message)
                .font(LibraryFonts.preview)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action, action: onAction)
                .font(LibraryFonts.preview)
                .foregroundStyle(Theme.accentText)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("\(identifier)-action")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.bgSecondary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

/// Every kept draft, with Open, Copy and Discard.
struct KeptDraftsSheet: View {
    let offers: KeptDraftOffers
    let onOpen: (LowercaseUUID) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(offers.offers) { offer in
                KeptDraftRow(offers: offers, offer: offer, onOpen: onOpen)
                    .listRowBackground(Theme.bgSecondary)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bgPrimary)
            .navigationTitle(KeptDraftCopy.sheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(KeptDraftCopy.done) { dismiss() }
                }
            }
            .onChange(of: offers.offers.isEmpty) { _, empty in if empty { dismiss() } }
        }
        .tint(Theme.accent)
    }
}

private struct KeptDraftRow: View {
    let offers: KeptDraftOffers
    let offer: KeptDraftOffers.Offer
    let onOpen: (LowercaseUUID) -> Void
    @State private var copied = false
    @State private var askingToDiscard = false

    var body: some View {
        let standing = offers.standing(of: offer)
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title)
                .font(LibraryFonts.rowTitle)
                .foregroundStyle(Theme.textPrimary)
            if let draft = offer.draft {
                Text(Date(timeIntervalSince1970: TimeInterval(draft.keptAt) / 1000), format: .dateTime.month().day().hour().minute())
                    .font(LibraryFonts.date)
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(verbatim: KeptDraftCopy.standing(standing))
                .font(LibraryFonts.preview)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 20) {
                if standing.mayRestore {
                    Button(KeptDraftCopy.open) {
                        offers.choose(offer)
                        onOpen(offer.noteId)
                    }
                        .accessibilityIdentifier("kept-draft-open")
                }
                if offer.draft != nil {
                    Button(copied ? KeptDraftCopy.copied : KeptDraftCopy.copy) {
                        if let text = offers.copyText(of: offer) {
                            UIPasteboard.general.string = text
                            copied = UIPasteboard.general.string == text
                        }
                    }
                    .accessibilityIdentifier("kept-draft-copy")
                }
                Button(KeptDraftCopy.discard, role: .destructive) { askingToDiscard = true }
                    .foregroundStyle(Theme.error)
                    .accessibilityIdentifier("kept-draft-discard")
            }
            .font(LibraryFonts.preview)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 6)
        .confirmationDialog(KeptDraftCopy.discardTitle, isPresented: $askingToDiscard, titleVisibility: .visible) {
            Button(KeptDraftCopy.discard, role: .destructive) { offers.discard(offer) }
            Button(KeptDraftCopy.keep, role: .cancel) {}
        } message: {
            Text(verbatim: KeptDraftCopy.discardMessage)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("kept-draft-row")
    }

    private var title: String {
        guard let draft = offer.draft else { return KeptDraftCopy.unreadableTitle }
        let trimmed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? KeptDraftCopy.untitled : String(trimmed.prefix(80))
    }
}

// MARK: The note screen

extension View {
    /// The note screen's offer of kept words for this note, above the editor.
    func keptDraftOffer(notes: SyncedNotes, noteId: LowercaseUUID) -> some View {
        modifier(KeptDraftOfferModifier(notes: notes, noteId: noteId))
    }
}

private struct KeptDraftOfferModifier: ViewModifier {
    let notes: SyncedNotes
    let noteId: LowercaseUUID
    @State private var refusal: KeptDraftOffers.RestoreRefusal?
    @State private var copied = false
    @State private var askingToDiscard = false

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            if let offer = notes.keptDrafts.offer(for: noteId) {
                banner(offer)
            }
        }
    }

    private func banner(_ offer: KeptDraftOffers.Offer) -> some View {
        let standing = notes.keptDrafts.standing(of: offer)
        return VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: KeptDraftCopy.offerTitle)
                .foregroundStyle(Theme.textPrimary)
            if let draft = offer.draft {
                Text(Date(timeIntervalSince1970: TimeInterval(draft.keptAt) / 1000), format: .dateTime.month().day().hour().minute())
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityIdentifier("kept-draft-offer-time")
            }
            Text(verbatim: refusal == .unsavedWordsOnScreen ? KeptDraftCopy.unsavedOnScreen : KeptDraftCopy.standing(standing))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 20) {
                if standing.mayRestore {
                    Button(KeptDraftCopy.restore) { refusal = notes.restoreDraft(noteId, slot: offer.slot) }
                        .accessibilityIdentifier("kept-draft-restore")
                }
                if offer.draft != nil {
                    Button(copied ? KeptDraftCopy.copied : KeptDraftCopy.copy) {
                        if let text = notes.keptDrafts.copyText(of: offer) {
                            UIPasteboard.general.string = text
                            copied = UIPasteboard.general.string == text
                        }
                    }
                    .accessibilityIdentifier("kept-draft-copy")
                }
                Button(KeptDraftCopy.discard, role: .destructive) { askingToDiscard = true }
                    .foregroundStyle(Theme.error)
                    .accessibilityIdentifier("kept-draft-discard")
            }
            .foregroundStyle(Theme.accentText)
            .buttonStyle(.borderless)
        }
        .font(SessionFonts.notice)
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.glassBorder, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .confirmationDialog(KeptDraftCopy.discardTitle, isPresented: $askingToDiscard, titleVisibility: .visible) {
            Button(KeptDraftCopy.discard, role: .destructive) { notes.keptDrafts.discard(offer) }
            Button(KeptDraftCopy.keep, role: .cancel) {}
        } message: {
            Text(verbatim: KeptDraftCopy.discardMessage)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("kept-draft-offer")
    }
}

extension NoteScreenModel {
    /// Puts a kept draft in the editor as unsaved words: the body, then the title. The
    /// registry has already checked that the screen held no unsaved words.
    /// False when the screen is not ready: nothing changed.
    func restoreKept(title: String, note: EditableNote) -> Bool {
        guard let controller, let saver = autosaver else { return false }
        controller.restoreUnsaved(note)
        titleView.text = title
        titleView.undoManager?.removeAllActions()
        saver.title = title
        return true
    }
}
