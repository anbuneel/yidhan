import SwiftUI
import YidhanCore
import YidhanStore

// Search in the library (172-2), after the web's search box and results
// (`docs/ui-layout.md`, "Search Operators" and "Empty search").
//
// - No query: the library in its chapters.
// - Operators only: the notes that pass, still in their chapters.
// - Free text: one ranked section, every result at once, the matched words marked.
// - Nothing found: "No matching notes" and "Clear search". This is not the empty
//   library ("Your notes await"), which `LibraryScreen` shows before search is offered.
//
// The query lives in `LibrarySearch`, in memory. Nothing here writes it anywhere: no
// scene storage, no state restoration, no pasteboard, no logging.

/// The library list with a search field above it.
struct SearchableLibrary: View {
    let notes: [LibraryNote]
    let refreshFailure: LibraryFailure?
    let now: Date
    let search: LibrarySearch
    let onLoad: () async -> Void
    /// The tag filter (172-1): the notes above are already filtered.
    var filter: LibraryTagFilter? = nil
    var actions: NoteActions? = nil
    var view: LibraryViewChoice = .list
    /// Opens a note from its card.
    let onOpen: (LowercaseUUID) -> Void

    @State private var isSearchPresented = false
    /// Kept here, over the search and under the open note, so a month the reader opened is
    /// still open when they come back. In memory only.
    @State private var chapterChoices: [LibraryChapter: Bool] = [:]

    var body: some View {
        results
            .librarySearchable(
                text: Binding(get: { search.query }, set: { search.setQuery($0) }),
                isPresented: $isSearchPresented,
                prompt: Text(SearchCopy.prompt)
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            // The tags sit at the bottom, above search and New note, within reach of the
            // thumb. A hairline keeps the last row from running into them.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let filter, !filter.tags.isEmpty || filter.onAddTag != nil {
                    VStack(spacing: 0) {
                        Rectangle().fill(Theme.glassBorder).frame(height: 1)
                        TagFilterBar(filter: filter)
                    }
                }
            }
            .onChange(of: filter?.tags.map(\.id)) { _, ids in
                if let ids { filter?.prune(Set(ids)) }
            }
            .task(id: announcement) {
                // Once typing stops, as on the web.
                guard let announcement else { return }
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }
                AccessibilityNotification.Announcement(announcement).post()
            }
    }

    @ViewBuilder private var results: some View {
        let outcome = search.outcome
        if outcome.isEmptyResult {
            SearchEmptyView(
                scopeLine: filter?.isActive == true ? TagCopy.nothingIn(filter?.scope ?? "", matches: search.query) : nil,
                onClear: {
                    search.clearQuery()
                    isSearchPresented = true
                },
                onSearchAll: filter?.isActive == true ? { filter?.clear() } : nil
            )
            .refreshableScroll(onLoad)
        } else if notes.isEmpty, let filter, filter.isActive {
            // The filter leaves nothing, and no search runs: the way back to every note.
            SearchEmptyView(scopeLine: nil, clearTitle: TagCopy.allNotes, onClear: filter.clear, onSearchAll: nil)
                .refreshableScroll(onLoad)
        } else {
            switch outcome {
            case .all:
                LibraryList(notes: notes, refreshFailure: refreshFailure, now: now, onLoad: onLoad, actions: actions, view: view, chapterChoices: $chapterChoices, onOpen: onOpen)
            case .filtered(let shown):
                LibraryList(notes: shown, refreshFailure: refreshFailure, now: now, onLoad: onLoad, actions: actions, view: view, chapterChoices: $chapterChoices, opensAll: true, onOpen: onOpen)
            case .ranked(let shown, let highlights):
                SearchResultsList(notes: shown, highlights: highlights, refreshFailure: refreshFailure, now: now, onLoad: onLoad, actions: actions, view: view, onOpen: onOpen)
            case .pending:
                SearchPendingView()
                    .refreshableScroll(onLoad)
            }
        }
    }

    private var announcement: String? {
        guard let shown = search.outcome.notes else { return nil }
        return SearchCopy.announcement(count: shown.count)
    }
}

/// Free-text results: one ranked section, in the order the search gave.
struct SearchResultsList: View {
    let notes: [LibraryNote]
    let highlights: [LowercaseUUID: [String]]
    let refreshFailure: LibraryFailure?
    let now: Date
    let onLoad: () async -> Void
    var actions: NoteActions? = nil
    var view: LibraryViewChoice = .list
    let onOpen: (LowercaseUUID) -> Void

    var body: some View {
        List {
            if let refreshFailure {
                Text(LibraryCopy.refreshFailed(refreshFailure))
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.textSecondary)
                    .listRowBackground(Theme.bgSecondary)
            }
            // A locked note never reaches here: it has no text to match.
            ForEach(notes) { note in
                if view == .cards {
                    // The result's marked title and snippet, on the card's sheet.
                    Button { onOpen(note.id) } label: {
                        SearchResultRow(note: note, terms: highlights[note.id] ?? [], now: now)
                            .noteCardSheet()
                    }
                    .buttonStyle(CardPressStyle())
                    .noteRowActions(note, actions)
                    .cardListRow()
                } else {
                    NavigationLink(value: note.id) {
                        SearchResultRow(note: note, terms: highlights[note.id] ?? [], now: now)
                    }
                    .noteRowActions(note, actions)
                    .listRowBackground(Theme.bgPrimary)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bgPrimary)
        .listRowSeparatorTint(Theme.glassBorder)
        .scrollDismissesKeyboard(.immediately)
        .refreshable { await onLoad() }
    }
}

/// A result: the title with its matches marked, then a snippet around the matches in
/// the body, or the usual preview when the body has none.
struct SearchResultRow: View {
    let note: LibraryNote
    let terms: [String]
    let now: Date

    @Environment(\.dynamicTypeSize) private var typeSize

    private var titleLine: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    }

    var body: some View {
        let title = note.preview?.title ?? NotePreview.untitled
        let snippet = SearchText.snippet(SearchText.snippetSource(title: note.title, content: note.content), terms: terms)
        VStack(alignment: .leading, spacing: 4) {
            titleLine {
                if note.pinned {
                    Image(systemName: "bookmark.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.brandMarigold)
                        .accessibilityLabel("Pinned")
                }
                Text(SearchHighlight.attributed(SearchText.highlight(title, terms: terms)))
                    .font(LibraryFonts.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                if !typeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                if let date = note.shownDate {
                    Text(verbatim: LibraryTime.relative(date, now: now))
                        .font(LibraryFonts.date)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
            if let snippet {
                Text(SearchHighlight.attributed(snippet))
                    .font(LibraryFonts.preview)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
            } else if let preview = note.preview?.preview, !preview.isEmpty {
                Text(verbatim: preview)
                    .font(LibraryFonts.preview)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            if let first = note.tags.first {
                Text(verbatim: note.tags.count > 1 ? "\(first.name) +\(note.tags.count - 1)" : first.name)
                    .font(LibraryFonts.tag)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// Marked text, after the web's `<mark>`: the accent glow behind the primary text.
enum SearchHighlight {
    static func attributed(_ runs: [SearchTextRun]) -> AttributedString {
        var result = AttributedString()
        for run in runs {
            // Plain text: a note's words are never read as markup.
            var piece = AttributedString(run.text)
            if run.isMatch {
                piece.backgroundColor = Theme.accentGlow
                piece.foregroundColor = Theme.textPrimary
            }
            result += piece
        }
        return result
    }
}

/// "No matching notes", with a way back to the whole library. With a tag filter on, the
/// web's line naming the tags, and "Search all notes" (172-1).
struct SearchEmptyView: View {
    var scopeLine: String? = nil
    var clearTitle: String = SearchCopy.clear
    let onClear: () -> Void
    var onSearchAll: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Text(SearchCopy.noMatches)
                .font(SessionFonts.title)
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            if let scopeLine {
                Text(verbatim: scopeLine)
                    .font(SessionFonts.body)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
            }
            // Accent text, not a filled button, as on the web.
            HStack(spacing: 24) {
                Button(clearTitle, action: onClear)
                if let onSearchAll {
                    Button(TagCopy.searchAllNotes, action: onSearchAll)
                }
            }
            .font(SessionFonts.body)
            .foregroundStyle(Theme.accentText)
            .buttonStyle(.borderless)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bgPrimary)
    }
}

/// Shown for a free-text query until the index of a fresh load is ready.
struct SearchPendingView: View {
    var body: some View {
        VStack(spacing: 16) {
            ProgressView().tint(Theme.accent)
            Text(SearchCopy.searching)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Search in the bottom toolbar from iOS 26, beside New note (`LibraryScreen` places
    /// it there). Before iOS 26 it is pinned at the top, under the title.
    @ViewBuilder func librarySearchable(text: Binding<String>, isPresented: Binding<Bool>, prompt: Text) -> some View {
        if #available(iOS 26.0, *) {
            searchable(text: text, isPresented: isPresented, placement: .toolbar, prompt: prompt)
        } else {
            searchable(text: text, isPresented: isPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        }
    }
}
