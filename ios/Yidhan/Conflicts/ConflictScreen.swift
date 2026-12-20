import SwiftUI
import YidhanCore

/// The conflict screen, after the web's `ConflictModal`: both versions one above the
/// other (the web shows them side by side on a wide screen), the paragraph changes, a
/// way to keep both, and Not now. Every colour is a theme token; type is Piazzolla,
/// scaled with Dynamic Type.
///
/// It decrypts nothing. It is handed a `NoteConflictPreview` the store opened in memory
/// (`SyncEngine.resolveConflict` and `LocalNoteDatabase.conflictPreview`). A version
/// that will not open is shown as locked, never dropped, and its button is off when
/// choosing it would save over it or copy nothing (`NoteConflictPreview.allows`).
///
/// 168-4 shows it in the debug gallery only. 168-5 or 172 presents it as a sheet when
/// a note in the library reads `conflict`, and passes `onResolve` as a call to
/// `SyncEngine.resolveConflict(noteId:choice:expected:keys:keysUserId:)` with the held
/// keys. `expected` is the token of the preview shown here: when the conflict changed
/// since (`ConflictResolveError.conflictChanged`), the caller opens a fresh preview.
struct ConflictScreen: View {
    let preview: NoteConflictPreview
    let onResolve: (NoteConflictChoice, NoteConflictToken) async throws -> Void
    let onDismiss: () -> Void

    @State private var resolving: NoteConflictChoice?
    @State private var failed = false

    private var isDelete: Bool { preview.isDeleteConflict }

    var body: some View {
        ZStack {
            Theme.bgPrimary.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    versionCard(
                        label: ConflictScreenCopy.thisDevice,
                        date: preview.localEditedAt,
                        version: preview.local,
                        choice: .local
                    )
                    versionCard(
                        label: ConflictScreenCopy.otherDevice,
                        date: preview.serverUpdatedAt,
                        version: preview.server,
                        choice: .server
                    )
                    if !isDelete, case .opened(_, let local) = preview.local, case .opened(_, let server) = preview.server {
                        changes(local: local, server: server)
                    }
                    if failed {
                        Text(ConflictScreenCopy.failed)
                            .font(SessionFonts.notice)
                            .foregroundStyle(Theme.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("conflict-failed")
                    }
                    footer
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .interactiveDismissDisabled(resolving != nil)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ConflictScreenCopy.title)
                .font(SessionFonts.title)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(isDelete ? ConflictScreenCopy.deletedHeader : ConflictScreenCopy.header)
                .font(SessionFonts.body)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func versionCard(label: String, date: Int64?, version: NoteConflictVersion, choice: NoteConflictChoice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    cardLabel(label)
                    Spacer(minLength: 8)
                    cardDate(date)
                }
                VStack(alignment: .leading, spacing: 4) {
                    cardLabel(label)
                    cardDate(date)
                }
            }
            switch version {
            case .opened(let title, let content):
                Text(title.isEmpty ? ConflictScreenCopy.untitled : title)
                    .font(LibraryFonts.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                Text(ConflictScreenCopy.preview(content))
                    .font(LibraryFonts.preview)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(4)
                Text(ConflictScreenCopy.words(ConflictText.wordCount(content)))
                    .font(LibraryFonts.tag)
                    .foregroundStyle(Theme.textSecondary)
            case .locked:
                Label {
                    Text(ConflictScreenCopy.lockedHeading)
                        .font(LibraryFonts.rowTitle)
                        .foregroundStyle(Theme.textPrimary)
                } icon: {
                    Image(systemName: "lock")
                        .foregroundStyle(Theme.textTertiary)
                        .accessibilityHidden(true)
                }
                Text(ConflictScreenCopy.lockedBody)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .deleted:
                Text(ConflictScreenCopy.deletedHeading)
                    .font(LibraryFonts.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(ConflictScreenCopy.deletedBody)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            choiceButton(choice)
                .padding(.top, 8)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(resolving == choice ? Theme.accent : Theme.glassBorder, lineWidth: resolving == choice ? 2 : 1)
        )
        .opacity(resolving != nil && resolving != choice && resolving != .both ? 0.5 : 1)
        .accessibilityElement(children: .contain)
    }

    private func cardLabel(_ text: String) -> some View {
        Text(text)
            .font(SessionFonts.label)
            .foregroundStyle(Theme.textSecondary)
    }

    @ViewBuilder
    private func cardDate(_ milliseconds: Int64?) -> some View {
        if let milliseconds {
            Text(Date(timeIntervalSince1970: Double(milliseconds) / 1000).formatted(date: .abbreviated, time: .shortened))
                .font(LibraryFonts.date)
                .foregroundStyle(Theme.textSecondary)
        }
    }

    private func choiceButton(_ choice: NoteConflictChoice) -> some View {
        let (title, working, label): (String, String, String) = switch (choice, isDelete) {
        case (.local, false): (ConflictScreenCopy.keepThis, ConflictScreenCopy.keeping, ConflictScreenCopy.keepLocalLabel)
        case (.local, true): (ConflictScreenCopy.restore, ConflictScreenCopy.restoring, ConflictScreenCopy.restoreLabel)
        case (_, false): (ConflictScreenCopy.keepThis, ConflictScreenCopy.keeping, ConflictScreenCopy.keepServerLabel)
        case (_, true): (ConflictScreenCopy.acceptDeletion, ConflictScreenCopy.accepting, ConflictScreenCopy.acceptDeletionLabel)
        }
        let chosen = resolving == choice
        return Button { resolve(choice) } label: {
            HStack(spacing: 8) {
                if chosen { ProgressView().tint(Theme.onAccent) }
                Text(chosen ? working : title)
            }
            .font(SessionFonts.button)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(chosen ? Theme.onAccent : Theme.accentText)
            .background(chosen ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent))
        }
        .buttonStyle(.plain)
        .disabled(resolving != nil || !preview.allows(choice))
        .opacity(preview.allows(choice) ? 1 : 0.5)
        .accessibilityLabel(label)
    }

    private func changes(local: String, server: String) -> some View {
        let diff = ConflictText.changes(local: ConflictText.paragraphs(local), server: ConflictText.paragraphs(server))
        return VStack(alignment: .leading, spacing: 8) {
            Text(ConflictScreenCopy.paragraphChanges)
                .font(SessionFonts.quietButton)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(diff.removed.enumerated()), id: \.offset) { _, line in
                (Text(ConflictScreenCopy.otherDevicePrefix).font(LibraryFonts.hint.font).foregroundStyle(Theme.textSecondary)
                    + Text(line).font(LibraryFonts.preview.font).strikethrough().foregroundStyle(Theme.textPrimary))
                    .font(LibraryFonts.preview)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(diff.added.enumerated()), id: \.offset) { _, line in
                (Text(ConflictScreenCopy.thisDevicePrefix).font(LibraryFonts.hint.font).foregroundStyle(Theme.textSecondary)
                    + Text(line).font(LibraryFonts.preview.font).underline().foregroundStyle(Theme.textPrimary))
                    .font(LibraryFonts.preview)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if diff.removed.isEmpty && diff.added.isEmpty {
                Text(ConflictScreenCopy.wordsMatch)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.textPrimary)
            }
            Text(ConflictScreenCopy.otherKept)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            let chosen = resolving == .both
            Button { resolve(.both) } label: {
                HStack(spacing: 8) {
                    if chosen { ProgressView().tint(Theme.onAccent) }
                    Text(chosen ? ConflictScreenCopy.creatingCopy : (isDelete ? ConflictScreenCopy.keepCopy : ConflictScreenCopy.keepBoth))
                        .multilineTextAlignment(.center)
                }
                .font(SessionFonts.button)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .foregroundStyle(chosen ? Theme.onAccent : Theme.textSecondary)
                .background(chosen ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
            }
            .buttonStyle(.plain)
            .disabled(resolving != nil || !preview.allows(.both))
            .opacity(preview.allows(.both) ? 1 : 0.5)
            .accessibilityLabel(isDelete ? ConflictScreenCopy.keepCopyLabel : ConflictScreenCopy.keepBothLabel)
            Text(isDelete ? ConflictScreenCopy.keepCopyHelper : ConflictScreenCopy.keepBothHelper)
                .hintStyle()
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(ConflictScreenCopy.notNow, action: onDismiss)
                .font(SessionFonts.quietButton)
                .foregroundStyle(Theme.textSecondary)
                .underline(pattern: .dot)
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .disabled(resolving != nil)
        }
        .frame(maxWidth: .infinity)
    }

    private func resolve(_ choice: NoteConflictChoice) {
        guard resolving == nil, preview.allows(choice) else { return }
        guard let token = preview.token else {
            failed = true
            return
        }
        resolving = choice
        failed = false
        Task {
            do {
                try await onResolve(choice, token)
                onDismiss()
            } catch {
                resolving = nil
                failed = true
            }
        }
    }
}
