import SwiftUI
import YidhanCore

// The library's card view, after the web's note card (`docs/ui-layout.md`, Note Card;
// `NoteCard.tsx`). One column on a phone. The card is the white sheet with the leaf
// corner, a hairline and a slight lift in light; the dark theme has no shadow
// (`DESIGN.md`, Themes). Cards are the default; List is the other choice, remembered per
// account on this device (`AppSettings.libraryView(for:)`).

/// The leaf corner, `--radius-card: 2px 24px 4px 24px` (top left, top right, bottom
/// right, bottom left). Note cards only; a list row never takes it.
let leafCorner = UnevenRoundedRectangle(
    topLeadingRadius: 2,
    bottomLeadingRadius: 24,
    bottomTrailingRadius: 4,
    topTrailingRadius: 24,
    style: .circular
)

/// The Cards / List choice and how to change it. Nil on a screen with no switch, which
/// shows cards.
struct LibraryViewSwitch {
    let current: LibraryViewChoice
    let set: (LibraryViewChoice) -> Void
}

/// The card's sheet: padding, the card colour with the web's faint green at the foot,
/// the hairline, and in light a slight lift.
private struct NoteCardSheet: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                leafCorner
                    .fill(Theme.cardBg)
                    // The web's gradient: the card colour, 3% toward the accent at the foot.
                    .overlay(leafCorner.fill(LinearGradient(colors: [.clear, Theme.accent.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
                    .overlay(leafCorner.stroke(Theme.glassBorder, lineWidth: 1))
                    // `--shadow-md`, in the text's green-black. None in dark.
                    .shadow(color: colorScheme == .dark ? .clear : Theme.textPrimary.opacity(0.04), radius: 1, y: 1)
                    .shadow(color: colorScheme == .dark ? .clear : Theme.textPrimary.opacity(0.07), radius: 8, y: 6)
            }
            .contentShape(.contextMenuPreview, leafCorner)
            .contentShape(.interaction, leafCorner)
    }
}

extension View {
    /// Wraps a note's content in the card's sheet.
    func noteCardSheet() -> some View {
        modifier(NoteCardSheet())
    }

    /// A card as a row of the library's `List`: no row fill or separator, and the gap
    /// between cards.
    func cardListRow() -> some View {
        self
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

}

/// A card is a button that opens its note: a real button, so VoiceOver reads the card
/// and opens it, and no disclosure chevron. It gives a little under the finger, as the
/// web's card does (`active:scale-[0.98]`).
struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// One note as a card: the title, up to five lines of preview, then the tags and the
/// date along the foot. A pinned card shows the marigold bookmark in its top right.
struct NoteCard: View {
    let note: LibraryNote
    let now: Date

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                // Plain text: a title is shown as stored, never read as markup.
                Text(verbatim: title)
                    .font(LibraryFonts.cardTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if note.pinned {
                    Image(systemName: "bookmark.fill")
                        .font(.footnote)
                        .foregroundStyle(Theme.brandMarigold)
                        .accessibilityLabel("Pinned")
                }
            }
            .padding(.bottom, preview.isEmpty ? 14 : 10)

            if !preview.isEmpty {
                // Five lines at most, ending in an ellipsis. Never faded.
                Text(verbatim: preview)
                    .font(LibraryFonts.cardPreview)
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(5)
                    .lineLimit(typeSize.isAccessibilitySize ? 8 : 5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 16)
            }

            footer
            CardSyncLine(state: note.syncState)
        }
        .noteCardSheet()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var footer: some View {
        let tags = TagCopy.cardLine(note.tags)
        let date = note.shownDate.map { LibraryTime.relative($0, now: now) }
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                if !tags.isEmpty { tagText(tags) }
                if let date { dateText(date) }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if !tags.isEmpty { tagText(tags) }
                Spacer(minLength: 0)
                if let date { dateText(date).layoutPriority(1) }
            }
        }
    }

    private func tagText(_ line: String) -> some View {
        Text(verbatim: line)
            .font(LibraryFonts.tag)
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
    }

    private func dateText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(LibraryFonts.date)
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
    }

    private var title: String { note.preview?.title ?? NotePreview.untitled }
    private var preview: String { note.preview?.preview ?? "" }
}

/// The test account's sync state under a card, as under a row (168-5).
private struct CardSyncLine: View {
    let state: LibraryNoteSyncState?

    var body: some View {
        switch state {
        case .pending:
            Text(verbatim: SyncCopy.pending)
                .font(LibraryFonts.date)
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 8)
        case .conflict:
            Label(SyncCopy.conflict, systemImage: "exclamationmark.triangle")
                .font(LibraryFonts.date)
                .foregroundStyle(Theme.accentText)
                .padding(.top, 8)
        case .synced, nil:
            EmptyView()
        }
    }
}

/// The View menu in the library's top bar: Cards or List.
struct LibraryViewMenu: View {
    let viewSwitch: LibraryViewSwitch

    var body: some View {
        Menu {
            Picker(LibraryViewCopy.title, selection: Binding(get: { viewSwitch.current }, set: { viewSwitch.set($0) })) {
                ForEach(LibraryViewChoice.allCases, id: \.self) { choice in
                    Label(choice.label, systemImage: choice.symbol).tag(choice)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(LibraryViewCopy.title, systemImage: viewSwitch.current.symbol)
        }
        .accessibilityLabel(LibraryViewCopy.accessibilityLabel(viewSwitch.current))
        .accessibilityIdentifier("library-view-menu")
    }
}

enum LibraryViewCopy {
    static let title = "View"

    static func accessibilityLabel(_ choice: LibraryViewChoice) -> String {
        "View: \(choice.label)"
    }
}

extension LibraryViewChoice {
    var symbol: String {
        switch self {
        case .cards: "rectangle.grid.1x2"
        case .list: "list.bullet"
        }
    }
}
