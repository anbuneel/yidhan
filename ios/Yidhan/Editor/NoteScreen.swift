import SwiftUI
import UIKit
import YidhanCore

/// One note on screen, in one of three states (167-5):
///
/// - Editable: the title field, the tags, the editor and, after a failed save, a banner
///   with Retry and Copy. The save status sits in the top bar (`NoteSaveStatus`).
/// - Read-only: the reader, with "Edit this note on the web" and the reason behind a
///   "Why?" button. No text view that takes input, so no keyboard, paste, drop,
///   dictation, shortcut or Undo reaches the note, and nothing is ever saved.
/// - Locked: the library's locked-note words. No note text at all.
///
/// Only `NoteScreenOpening.editable` holds a `NoteForEditing`, so only that state can
/// make an editor or an autosaver. The model is built by the caller: the debug gallery,
/// and the library for the test account (`SyncedNotes`, 168-5).
@MainActor
@Observable
final class NoteScreenModel {
    enum Content {
        case editable(NoteEditorController, NoteAutosaver)
        case readOnly(ReadOnlyNote, NoteDocument?)
        case locked
    }

    let content: Content
    /// Copy hides the failed-save banner, as on the web, for the text it copied. Any
    /// later edit, title change or save attempt brings it back while a save has failed.
    /// Kept as what was hidden, not a flag cleared on a state change: a second failure
    /// with the same error is no change of state.
    private var bannerHiddenFor: (revision: Int, title: String)?
    private(set) var copyFailed = false
    var askingToLeave = false
    private(set) var isClosed = false
    /// The server confirmed the content the editor's words are based on (168-5). Only
    /// then may the status line say "Synced". Set by the sync wiring; false otherwise.
    var serverConfirmed = false
    private var isComposingTitle = false
    @ObservationIgnored let titleView = NoteTitleTextView()
    /// Called once the screen may go away.
    @ObservationIgnored var onClose: (() -> Void)?

    init(opening: NoteScreenOpening, makeSaver: (NoteForEditing, EditorSession) -> NoteAutosaver) {
        switch opening {
        case .editable(let note):
            let controller = NoteEditorController(note: note.note)
            let saver = makeSaver(note, controller.session)
            controller.onEdit = { [weak saver] in saver?.editorDidChange() }
            content = .editable(controller, saver)
            titleView.text = note.title
            titleView.onChange = { [weak saver] text in saver?.title = text }
            titleView.onComposing = { [weak self] in self?.setComposingTitle($0) }
            titleView.onReturn = { [weak controller] in
                guard let controller else { return }
                controller.textView.becomeFirstResponder()
                controller.setSelection(NSRange(location: 0, length: 0))
                controller.scrollCaretIntoView()
            }
        case .readOnly(let note):
            content = .readOnly(note, try? NoteHTMLParser.parse(note.html))
        case .locked:
            content = .locked
        }
    }

    var autosaver: NoteAutosaver? {
        if case .editable(_, let saver) = content { return saver }
        return nil
    }

    /// Nothing written yet: no title and an empty first paragraph.
    var isEmpty: Bool {
        guard case .editable(let controller, let saver) = content else { return false }
        return saver.title.isEmpty && controller.isEmpty
    }

    /// A word is being composed in the title or the body. It is not saved, so the status
    /// line claims nothing until it ends.
    var isComposing: Bool { isComposingTitle || controller?.isComposing == true }

    private func setComposingTitle(_ value: Bool) {
        if isComposingTitle != value { isComposingTitle = value }
    }

    var controller: NoteEditorController? {
        if case .editable(let controller, _) = content { return controller }
        return nil
    }

    /// Whether the failed-save banner shows: on every failed save, unless Copy hid it
    /// and nothing changed or was saved since.
    var showsFailedSaveBanner: Bool {
        guard case .editable(let controller, let saver) = content, case .failed = saver.state else { return false }
        guard let hidden = bannerHiddenFor else { return true }
        return hidden.revision != controller.revision || !hidden.title.utf8.elementsEqual(saver.title.utf8)
    }

    /// Commits whatever an input method is still composing, in the title and in the
    /// body, and hands the title to the autosaver. Every save, Copy and flush runs this
    /// first, so the words on screen are the words saved or copied.
    func commitComposition() {
        guard case .editable(let controller, let saver) = content else { return }
        controller.commitComposition()
        titleView.unmarkText()
        setComposingTitle(false)
        if !saver.title.utf8.elementsEqual(titleView.text.utf8) { saver.title = titleView.text }
    }

    /// The flush the app calls when the scene goes to the background or the vault
    /// locks (`SyncedNotes`, 168-5). Returns false when words are left unsaved.
    @discardableResult
    func flush(_ reason: NoteAutosaver.Reason) -> Bool {
        guard let saver = autosaver else { return true }
        commitComposition()
        bannerHiddenFor = nil
        return saver.flush(reason)
    }

    /// Saves the text on screen now: the newest words, not those at the failure.
    func retry() {
        guard let saver = autosaver else { return }
        copyFailed = false
        commitComposition()
        bannerHiddenFor = nil
        saver.retry()
    }

    /// The text Copy puts on the pasteboard (`NoteCopyText`), after committing any
    /// composing text.
    var copyText: String? {
        guard case .editable(let controller, let saver) = content else { return nil }
        commitComposition()
        return NoteCopyText.text(title: saver.title, document: controller.session.document)
    }

    @discardableResult
    func copy(to pasteboard: UIPasteboard = .general) -> Bool {
        guard let text = copyText else { return false }
        pasteboard.string = text
        copyFailed = pasteboard.string != text
        if !copyFailed, let controller, let saver = autosaver {
            bannerHiddenFor = (controller.revision, saver.title)
        }
        return !copyFailed
    }

    /// Close: saves first. Only a save that fails with words unsaved stops it, and asks.
    func requestClose() {
        guard let saver = autosaver else {
            finishClose()
            return
        }
        commitComposition()
        bannerHiddenFor = nil
        saver.flush(.close)
        if saver.holdsUnsavedWords, case .failed = saver.state {
            askingToLeave = true
            return
        }
        saver.close()
        finishClose()
    }

    func copyAndLeave() {
        guard copy() else { return }
        leaveWithoutSaving()
    }

    func leaveWithoutSaving() {
        autosaver?.close()
        finishClose()
    }

    private func finishClose() {
        askingToLeave = false
        isClosed = true
        onClose?()
    }
}

struct NoteScreen<TagLine: View>: View {
    @Bindable var model: NoteScreenModel
    /// Under the title of an editable note.
    @ViewBuilder var tagLine: TagLine

    var body: some View {
        Group {
            switch model.content {
            case .editable(let controller, let saver):
                EditableNoteView(model: model, controller: controller, saver: saver, tagLine: tagLine)
            case .readOnly(let note, let document):
                ReadOnlyNoteView(note: note, document: document)
            case .locked:
                LockedNoteView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cardBg)
    }
}

extension NoteScreen where TagLine == EmptyView {
    init(model: NoteScreenModel) { self.init(model: model) { EmptyView() } }
}

/// "Synced", "Saved here" or "Not saved", for the middle of the top bar. Nothing while an
/// edit waits for its save, and nothing on an empty note.
struct NoteSaveStatus: View {
    let model: NoteScreenModel

    var body: some View {
        if let saver = model.autosaver, let status = NoteSaveCopy.status(
            saver.state,
            holdsUnsavedWords: saver.holdsUnsavedWords,
            isComposing: model.isComposing,
            serverConfirmed: model.serverConfirmed
        ), isFailed || !model.isEmpty {
            Text(verbatim: status)
                .font(LibraryFonts.date)
                .foregroundStyle(isFailed ? Theme.error : Theme.textSecondary)
                .lineLimit(1)
                // The bar does not grow, so neither do its words past this size.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityIdentifier("note-save-status")
        }
    }

    private var isFailed: Bool {
        if case .failed = model.autosaver?.state { return true }
        return false
    }
}

private struct EditableNoteView<TagLine: View>: View {
    @Bindable var model: NoteScreenModel
    let controller: NoteEditorController
    let saver: NoteAutosaver
    let tagLine: TagLine

    var body: some View {
        VStack(spacing: 0) {
            NoteTitleField(textView: model.titleView)
            tagLine
            NoteEditorView(controller: controller)
        }
        // At the top, not the bottom as on the web: at the largest text sizes the
        // keyboard and toolbar fill the bottom, and Retry and Copy must stay in reach.
        .safeAreaInset(edge: .top, spacing: 0) {
            if case .failed(let failure) = saver.state, model.showsFailedSaveBanner {
                FailedSaveBanner(model: model, failure: failure)
            }
        }
        .confirmationDialog(NoteSaveCopy.leaveTitle, isPresented: $model.askingToLeave, titleVisibility: .visible) {
            Button(NoteSaveCopy.leaveCopy) { model.copyAndLeave() }
            Button(NoteSaveCopy.leaveAnyway, role: .destructive) { model.leaveWithoutSaving() }
            Button(NoteSaveCopy.stay, role: .cancel) {}
        } message: {
            Text(verbatim: NoteSaveCopy.leaveMessage)
        }
    }
}

/// The web's save error banner: "Not saved", a detail line when there is one, Retry
/// and Copy.
private struct FailedSaveBanner: View {
    let model: NoteScreenModel
    let failure: NoteAutosaverFailure

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: NoteSaveCopy.notSaved)
                    .foregroundStyle(Theme.textPrimary)
                if let detail = NoteSaveCopy.detail(failure) {
                    Text(verbatim: detail).foregroundStyle(Theme.textSecondary)
                }
                if model.copyFailed {
                    Text(verbatim: NoteSaveCopy.copyFailed).foregroundStyle(Theme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            Button(NoteSaveCopy.retry) { model.retry() }
                .buttonStyle(BannerButtonStyle(primary: true))
                .accessibilityIdentifier("note-save-retry")
            Button(NoteSaveCopy.copy) { model.copy() }
                .buttonStyle(BannerButtonStyle(primary: false))
                .accessibilityIdentifier("note-save-copy")
        }
        .font(SessionFonts.notice)
        .lineSpacing(3)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.error, lineWidth: 1))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        // Like the toolbar, the banner stops growing at the first accessibility size, so
        // Retry and Copy fit on one row.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-save-banner")
    }
}

private struct BannerButtonStyle: ButtonStyle {
    let primary: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(SessionFonts.quietButton)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(primary ? Theme.ctaText : Theme.textSecondary)
            .background(primary ? Theme.ctaBg : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(primary ? Color.clear : Theme.glassBorder, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The reader, with a quiet line above it. The reason is behind "Why?", so it stays
/// out of the way of the text.
private struct ReadOnlyNoteView: View {
    let note: ReadOnlyNote
    let document: NoteDocument?
    @State private var showsReason = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(verbatim: NoteScreenCopy.editOnWeb)
                        .foregroundStyle(Theme.textSecondary)
                        .accessibilityIdentifier("note-read-only-banner")
                    Spacer()
                    Button(NoteScreenCopy.whyButton) { showsReason.toggle() }
                        .foregroundStyle(Theme.accentText)
                        .accessibilityIdentifier("note-read-only-why")
                }
                if showsReason {
                    Text(verbatim: NoteScreenCopy.reason(note.why))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("note-read-only-reason")
                }
            }
            .font(LibraryFonts.hint)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Theme.bgTertiary)
            if let document {
                NoteDocumentView(document: document, header: note.title.isEmpty ? nil : AnyView(
                    Text(verbatim: note.title)
                        .font(LibraryFonts.readerTitle)
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                ))
            } else {
                LockedNoteView()
            }
        }
    }
}

private struct LockedNoteView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LibraryCopy.lockedTitle)
                .font(LibraryFonts.rowTitle)
                .foregroundStyle(Theme.textPrimary)
            Text(LibraryCopy.lockedBody)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("note-locked")
    }
}
