import SwiftUI
import UIKit
import YidhanCore

/// The share button of a note: the letter, then the readable copies, which are not
/// encrypted and say so.
struct NoteShareMenu: View {
    let model: NoteScreenModel
    /// Nil where a letter is not offered: a read-only note, or one removed on another
    /// device.
    let onLetter: (() -> Void)?
    let onRequest: (ShareRequest) -> Void

    @State private var copied = false
    @State private var copyFailed = false

    var body: some View {
        Menu {
            if let onLetter {
                Button(LetterCopy.menuItem, systemImage: "envelope", action: onLetter)
                    .accessibilityIdentifier("note-share-letter")
            }
            Section(NoteShareCopy.copiesHeading) {
                Button(NoteShareCopy.pdf, systemImage: "doc") {
                    if let file = model.pdfFile { onRequest(.share([file])) }
                }
                .accessibilityIdentifier("note-share-pdf")
                if UIPrintInteractionController.isPrintingAvailable {
                    Button(NoteShareCopy.print, systemImage: "printer") {
                        if let file = model.pdfFile { onRequest(.print(file)) }
                    }
                    .accessibilityIdentifier("note-print")
                }
                Button(NoteShareCopy.copyText, systemImage: "doc.on.doc", action: copy)
                    .accessibilityIdentifier("note-copy-text")
            }
        } label: {
            Label(copied ? NoteShareCopy.copied : NoteShareCopy.menu, systemImage: copied ? "checkmark" : "square.and.arrow.up")
        }
        .accessibilityIdentifier("note-share")
        .alert(NoteShareCopy.copyFailedTitle, isPresented: $copyFailed) {
            Button(NoteShareCopy.ok, role: .cancel) {}
        } message: {
            Text(verbatim: NoteShareCopy.copyFailedMessage)
        }
        // The tick shows for a moment. A second copy starts the wait again.
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }

    private func copy() {
        guard model.copyForSharing() else {
            copyFailed = true
            return
        }
        copied = true
        UIAccessibility.post(notification: .announcement, argument: NoteShareCopy.copied)
    }
}

extension NoteScreenModel {
    /// The words a copy holds: what is on screen now, saved or not. Nil for a locked note
    /// and for a screen that has closed, so neither can be shared.
    private var wordsToShare: (title: String, document: NoteDocument, text: String)? {
        guard !isClosed else { return nil }
        switch content {
        case .editable(let controller, let saver):
            commitComposition()
            let words = controller.session.document
            guard let document = try? NoteHTMLParser.parse(NoteHTMLSerializer.serialize(words)) else { return nil }
            return (saver.title, document, NoteCopyText.text(title: saver.title, document: words))
        case .readOnly(let note, let document?):
            return (note.title, document, NoteCopyText.text(title: note.title, document: document))
        case .readOnly(_, nil), .locked:
            return nil
        }
    }

    /// Whether the share menu shows at all. It reads no words, so a redraw costs nothing.
    var offersCopies: Bool {
        guard !isClosed else { return false }
        return switch content {
        case .editable, .readOnly(_, .some): true
        case .readOnly(_, nil), .locked: false
        }
    }

    var pdfFile: SharedFile? {
        guard let words = wordsToShare else { return nil }
        return SharedFile(
            name: NoteShareCopy.fileName(title: words.title, fileExtension: "pdf"),
            data: NotePDF.data(title: words.title, document: words.document),
            type: .pdf
        )
    }

    /// Copy from the share menu. Unlike `copy`, it leaves the failed-save banner alone: a
    /// copy made just before a save fails must not hide that the save failed.
    func copyForSharing(to pasteboard: UIPasteboard = .general) -> Bool {
        guard let text = wordsToShare?.text else { return false }
        pasteboard.string = text
        return pasteboard.string == text
    }
}
