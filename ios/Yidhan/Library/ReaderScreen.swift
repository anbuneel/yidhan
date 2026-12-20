import SwiftUI
import YidhanCore

/// One note, read-only, in the renderer. A locked note never gets here: the library
/// gives it no link, and `Library.noteForReading` returns nil for it. If the note is gone
/// (the library was cleared while this screen was on its way in), nothing is shown.
struct ReaderScreen: View {
    let note: LibraryNote?
    @Environment(\.readingScale) private var readingScale

    var body: some View {
        Group {
            if let note, !note.decryptionFailed {
                switch Result(catching: { try NoteHTMLParser.parse(note.content) }) {
                case .success(let document):
                    NoteDocumentView(document: document, header: AnyView(title(for: note)))
                case .failure:
                    unavailable
                }
            } else {
                unavailable
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cardBg)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The stored title as plain text. An untitled note shows no heading here: its first
    /// line is already the top of the body.
    @ViewBuilder private func title(for note: LibraryNote) -> some View {
        if !note.title.isEmpty {
            Text(verbatim: note.title)
                // `LibraryFonts.readerTitle` at the reading text size.
                .font(.custom(AppFonts.regularName, size: AppFonts.noteTitleSize * readingScale, relativeTo: .title))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unavailable: some View {
        Text(LibraryCopy.lockedTitle)
            .font(LibraryFonts.preview)
            .foregroundStyle(Theme.textSecondary)
            .padding()
    }
}

/// Covers the whole window while the scene is not active, so the App Switcher snapshot
/// shows the logo, not a note or a title. It only covers: it does not lock.
struct PrivacyCoverView: View {
    var body: some View {
        ZStack {
            Theme.bgPrimary.ignoresSafeArea()
            LogoMark()
                .frame(width: 72, height: 72)
        }
        .accessibilityHidden(true)
    }
}
