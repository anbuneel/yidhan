import SwiftUI
import YidhanCore
import YidhanStore

// The library of 166-2: read-only. Each view takes plain values and closures, so the
// debug gallery can show any state without a server. `SessionRootView` binds them to
// `AppSession`.
//
// Nothing decrypted leaves memory from here: no @SceneStorage, no state restoration, no
// pasteboard write, no logging. The navigation path holds note ids only, and it lives in
// view state that goes when the session leaves `.unlocked`.

/// Fonts for the library, scaled with Dynamic Type. Titles, excerpts and headings are
/// the serif; dates, tags, the filter row and hints are the sans (`AppFont`).
enum LibraryFonts {
    static let rowTitle = AppFont.serif(size: 18, relativeTo: .headline)
    /// A note's excerpt, in a row, a search result, a faded note or a conflict.
    static let preview = AppFont.serif(size: 15, relativeTo: .subheadline)
    /// What the app says at the excerpt's size: hints, banners, errors, loading words,
    /// and the small buttons beside them.
    static let hint = AppFont.sans(size: 15, relativeTo: .subheadline)
    /// Dates and relative times, upright (`DESIGN.md`: italic is for emphasis in notes).
    static let date = AppFont.sans(size: 13, relativeTo: .caption)
    static let tag = AppFont.sans(size: 13, relativeTo: .caption)
    /// A tag's name in the tag sheet, at the row title's size.
    static let tagRow = AppFont.sans(size: 18, relativeTo: .headline)
    /// The filter row's words, at the web's `text-sm`. "+ Tag" is weight 500 there; the
    /// bundle has no Medium, so it takes SemiBold, as the session screens' quiet buttons do.
    static let filterTag = AppFont.sans(size: 14, relativeTo: .footnote)
    static let filterAdd = AppFont.sans(size: 14, relativeTo: .footnote, semibold: true)
    /// The card's title and preview (`NoteCard.tsx`: `text-xl` semibold, and the preview
    /// at the row's size, which reads better than the web's 14px on a phone).
    static let cardTitle = AppFont.serif(size: 20, relativeTo: .title3, semibold: true)
    static let cardPreview = AppFont.serif(size: 15, relativeTo: .subheadline)
    static let barTitle = AppFont.serif(size: AppFonts.barTitleSize, relativeTo: .headline, semibold: true)
    /// A section heading ("This week", a settings section).
    static let chapter = AppFont.serif(size: 14, relativeTo: .footnote, semibold: true)
    /// The first titles on a folded month's line.
    static let chapterTitles = AppFont.serif(size: 14, relativeTo: .footnote)
    static let readerTitle = AppFont.serif(size: AppFonts.noteTitleSize, relativeTo: .title)
}

struct LibraryScreen: View {
    let state: Library.State
    let isRefreshing: Bool
    let now: Date
    /// The note to open, or nil when it must not open (locked, or gone).
    let noteForReading: (LowercaseUUID) -> LibraryNote?
    let onLoad: () async -> Void
    let onLock: () -> Void
    let onSignOut: () -> Void
    /// Search over the loaded notes (172-2).
    let search: LibrarySearch
    /// Opens settings. Nil: no Settings item.
    let onSettings: (() -> Void)?
    /// The test account's editing and sync (168-5). Nil for every other account: the
    /// read-only library, with the reader and no New note button.
    let sync: LibrarySyncActions?
    /// The tag filter (172-1). Nil: no filter bar.
    let tagFilter: LibraryTagFilter?
    /// Cards or List, and the View menu that changes it. Nil: cards, and no menu.
    let viewSwitch: LibraryViewSwitch?
    /// The line for an account with no recovery key. Nil: not due.
    let recoveryReminder: RecoveryReminderActions?

    @State private var path: [LowercaseUUID] = []
    @State private var showsFaded = false
    @State private var editingTag: TagEditorSheet.Mode?

    init(
        state: Library.State,
        isRefreshing: Bool,
        now: Date,
        noteForReading: @escaping (LowercaseUUID) -> LibraryNote?,
        onLoad: @escaping () async -> Void,
        onLock: @escaping () -> Void,
        onSignOut: @escaping () -> Void,
        search: LibrarySearch,
        onSettings: (() -> Void)? = nil,
        sync: LibrarySyncActions? = nil,
        tagFilter: LibraryTagFilter? = nil,
        viewSwitch: LibraryViewSwitch? = nil,
        recoveryReminder: RecoveryReminderActions? = nil,
        initialPath: [LowercaseUUID] = []
    ) {
        self.state = state
        self.isRefreshing = isRefreshing
        self.now = now
        self.noteForReading = noteForReading
        self.onLoad = onLoad
        self.onLock = onLock
        self.onSignOut = onSignOut
        self.search = search
        self.onSettings = onSettings
        self.sync = sync
        self.tagFilter = tagFilter
        self.viewSwitch = viewSwitch
        self.recoveryReminder = recoveryReminder
        _path = State(initialValue: initialPath)
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bgPrimary)
                .navigationTitle(LibraryCopy.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Theme.bgPrimary, for: .navigationBar)
                .toolbar { toolbar }
                .navigationDestination(for: LowercaseUUID.self) { id in
                    if let sync {
                        sync.destination(id)
                    } else {
                        ReaderScreen(note: noteForReading(id))
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        if let behind = sync?.databaseBehind {
                            DatabaseBehindBanner(applied: behind.applied, required: behind.required, onCheckAgain: sync?.onCheckAgain ?? {})
                        } else if let outdated = sync?.clientOutdated {
                            ClientUpdateBanner(
                                client: outdated.client,
                                minimum: outdated.min,
                                isChecking: sync?.isCheckingClientVersion ?? false,
                                onCheckAgain: sync?.onCheckClientVersion ?? {}
                            )
                        }
                        if let status = sync?.status { SyncStatusLineView(model: status) }
                        if let kept = sync?.keptDrafts { KeptDraftsNotice(offers: kept) { path.append($0) } }
                        // Never beside a banner that says the app cannot write.
                        if let recoveryReminder, sync?.databaseBehind == nil, sync?.clientOutdated == nil {
                            RecoveryReminderBanner(actions: recoveryReminder)
                        }
                    }
                }
                // An inset, not an overlay, so the notice sits above the tag row instead
                // of covering it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let actions = sync?.actions { NoteActionNotice(actions: actions) }
                }
        }
        .tint(Theme.accent)
        .sheet(isPresented: $showsFaded) {
            // The root view's cover does not reach a sheet, and this one shows note text.
            if let actions = sync?.actions { FadedNotesScreen(actions: actions, now: now).privacyCover() }
        }
        .sheet(item: $editingTag) { mode in
            if let actions = sync?.actions { TagEditorSheet(actions: actions, mode: mode).privacyCover() }
        }
    }

    /// The filter, with add and edit for the test account.
    private var filter: LibraryTagFilter? {
        guard var filter = tagFilter else { return nil }
        if sync?.actions != nil {
            filter.onAddTag = { editingTag = .create(attachTo: nil) }
            filter.onEditTag = { editingTag = .edit($0) }
        }
        return filter
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .idle, .loading:
            LibraryLoadingView()
        case .failed(let failure):
            LibraryMessageView(
                title: LibraryCopy.failureTitle(failure),
                message: LibraryCopy.failureBody(failure),
                isError: true,
                action: (LibraryCopy.retry, { Task { await onLoad() } })
            )
            .refreshableScroll(onLoad)
        case .loaded(let notes, let refreshFailure):
            if notes.isEmpty, let refreshFailure {
                // An empty list from before, and the refresh failed: say so, or a failed
                // refresh would read as "nothing written yet".
                LibraryMessageView(
                    title: LibraryCopy.failureTitle(refreshFailure),
                    message: LibraryCopy.failureBody(refreshFailure),
                    isError: true,
                    action: (LibraryCopy.retry, { Task { await onLoad() } })
                )
                .refreshableScroll(onLoad)
            } else if notes.isEmpty {
                LibraryMessageView(title: LibraryCopy.emptyTitle, message: LibraryCopy.emptyBody, isError: false, showsLogo: true, action: nil)
                    .refreshableScroll(onLoad)
            } else {
                SearchableLibrary(
                    notes: filter?.visibleNotes ?? notes, refreshFailure: refreshFailure, now: now, search: search, onLoad: onLoad,
                    filter: filter, actions: sync?.actions, view: viewSwitch?.current ?? .default,
                    onOpen: { path.append($0) }
                )
            }
        }
    }

    private var canCreate: Bool { sync != nil && sync?.databaseBehind == nil }

    private var newNoteButton: some View {
        Button(SyncCopy.newNote, systemImage: "square.and.pencil") {
            if let id = sync?.onNewNote() { path.append(id) }
        }
        .accessibilityIdentifier("library-new-note")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        // Drawn here: this bar ignores the title font set in `AppFonts`.
        ToolbarItem(placement: .principal) {
            Text(LibraryCopy.title)
                .font(LibraryFonts.barTitle)
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
        }
        // One row at the bottom, where the thumb is: search, then New note. Before iOS 26
        // search stays at the top (`librarySearchable`) and New note sits alone at the right.
        if #available(iOS 26.0, *) {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            if canCreate {
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { newNoteButton }
            }
        } else if canCreate {
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                newNoteButton
            }
        }
        // Where New note was: the View menu, Cards or List. Only over a library with notes.
        if let viewSwitch, case .loaded(let notes, _) = state, !notes.isEmpty {
            ToolbarItem(placement: .topBarLeading) { LibraryViewMenu(viewSwitch: viewSwitch) }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if sync?.actions != nil {
                    Button(NoteActionCopy.fadedTitle, systemImage: "trash") { showsFaded = true }
                        .accessibilityIdentifier("library-faded")
                }
                if let onSettings {
                    Button(SettingsCopy.title, systemImage: "gearshape", action: onSettings)
                }
                if sync?.actions != nil || onSettings != nil {
                    Divider()
                }
                Button(LibraryCopy.lockNow, systemImage: "lock", action: onLock)
                Button(LibraryCopy.signOut, systemImage: "rectangle.portrait.and.arrow.right", action: onSignOut)
            } label: {
                Label("Account", systemImage: "lock")
            }
            .accessibilityLabel(onSettings == nil ? "Lock or sign out" : "Settings, lock or sign out")
        }
    }
}

/// The notes in their chapters, with pull to refresh.
struct LibraryList: View {
    let notes: [LibraryNote]
    let refreshFailure: LibraryFailure?
    let now: Date
    let onLoad: () async -> Void
    /// The test account's pin and delete (172-1).
    var actions: NoteActions? = nil
    /// Cards or one line per note. Display only: the chapters and order are the same.
    var view: LibraryViewChoice = .list
    /// The chapters the reader opened or folded. The rest are as `startsOpen` has them.
    @Binding var chapterChoices: [LibraryChapter: Bool]
    /// A search by operator opens every chapter, so each match shows.
    var opensAll = false
    /// Opens a note from its card. A row is a `NavigationLink` and does not need it.
    let onOpen: (LowercaseUUID) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let sections = LibrarySection.group(notes, now: now)
        List {
            if let refreshFailure {
                Text(LibraryCopy.refreshFailed(refreshFailure))
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.textSecondary)
                    .listRowBackground(Theme.bgSecondary)
            }
            ForEach(sections) { section in
                let isOpen = isOpen(section, in: sections)
                Section {
                    ForEach(isOpen ? section.notes : []) { note in
                        if view == .cards {
                            card(note)
                        } else if note.decryptionFailed {
                            // Locked: nothing to open. It is not a link.
                            LockedNoteRow(note: note, now: now) { Task { await onLoad() } }
                                .listRowBackground(Theme.bgPrimary)
                        } else {
                            NavigationLink(value: note.id) {
                                NoteRow(note: note, now: now)
                            }
                            .noteRowActions(note, actions)
                            .listRowBackground(Theme.bgPrimary)
                        }
                    }
                } header: {
                    if section.chapter.isOlder, !opensAll {
                        OlderChapterHeader(section: section, isOpen: isOpen) {
                            withAnimation(reduceMotion ? nil : .default) { chapterChoices[section.chapter] = !isOpen }
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .overlay(alignment: .top) {
                            if section.chapter != sections.first?.chapter {
                                Rectangle().fill(Theme.glassBorder).frame(height: 1)
                            }
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            Text(section.chapter.label).font(LibraryFonts.chapter)
                            Spacer()
                            Text(verbatim: "\(section.notes.count)").font(LibraryFonts.date)
                        }
                        .foregroundStyle(Theme.textSecondary)
                        .textCase(nil)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(LibraryCopy.chapter(section.chapter.label, count: section.notes.count))
                        .accessibilityAddTraits(.isHeader)
                    }
                }
                // Folded months sit one under the other, as lines of one list. One that follows
                // notes has room over it.
                .sectionSpacing(section.chapter.isOlder ? (followsNotes(section, in: sections) ? 16 : 0) : nil)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bgPrimary)
        .listRowSeparatorTint(Theme.glassBorder)
        .refreshable { await onLoad() }
    }

    private func isOpen(_ section: LibrarySection, in sections: [LibrarySection]) -> Bool {
        opensAll || (chapterChoices[section.chapter]
            ?? LibrarySection.startsOpen(section.chapter, first: sections.first?.chapter, noteCount: notes.count))
    }

    private func followsNotes(_ section: LibrarySection, in sections: [LibrarySection]) -> Bool {
        guard let index = sections.firstIndex(where: { $0.id == section.id }), index > 0 else { return false }
        return isOpen(sections[index - 1], in: sections)
    }

    /// A note as a card. A locked note is a card too, with nothing to open, as on the web.
    @ViewBuilder private func card(_ note: LibraryNote) -> some View {
        if note.decryptionFailed {
            LockedNoteRow(note: note, now: now) { Task { await onLoad() } }
                .noteCardSheet()
                .cardListRow()
        } else {
            Button { onOpen(note.id) } label: {
                NoteCard(note: note, now: now)
            }
            .buttonStyle(CardPressStyle())
            .noteRowActions(note, actions)
            .cardListRow()
        }
    }
}

/// A month or a year: one line with its name, its first titles while folded, its count and
/// an arrow. The whole line is the button, and the notes open in place under it.
private struct OlderChapterHeader: View {
    let section: LibrarySection
    let isOpen: Bool
    let onToggle: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: onToggle) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(section.chapter.label)
                    .font(LibraryFonts.chapter)
                    .layoutPriority(1)
                // At the accessibility sizes there is no room for the titles.
                if !isOpen, !typeSize.isAccessibilitySize {
                    Text(verbatim: section.firstTitles)
                        .font(LibraryFonts.chapterTitles)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(verbatim: "\(section.notes.count)")
                    .font(LibraryFonts.date)
                    .layoutPriority(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .foregroundStyle(Theme.textSecondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LibraryCopy.chapter(section.chapter.label, count: section.notes.count))
        .accessibilityValue(isOpen ? LibraryCopy.chapterOpen : LibraryCopy.chapterFolded)
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityAction(.default, onToggle)
        .accessibilityIdentifier("chapter-\(section.chapter.key)")
    }
}

/// One note on the list, after the web's list row on a phone: the title and the date on
/// the first line, one line of preview, then one tag name and "+N".
struct NoteRow: View {
    let note: LibraryNote
    let now: Date

    @Environment(\.dynamicTypeSize) private var typeSize

    /// At the accessibility sizes the date goes under the title, so neither is squeezed.
    private var titleLine: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            titleLine {
                if note.pinned {
                    Image(systemName: "bookmark.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.brandMarigold)
                        .accessibilityLabel("Pinned")
                }
                // Plain text: a title is shown as stored, never read as markup.
                Text(verbatim: title)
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
            if !preview.isEmpty {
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
            // The test account's rows only (168-5): every other row has no sync state.
            switch note.syncState {
            case .pending:
                Text(verbatim: SyncCopy.pending)
                    .font(LibraryFonts.date)
                    .foregroundStyle(Theme.textSecondary)
            case .conflict:
                Label(SyncCopy.conflict, systemImage: "exclamationmark.triangle")
                    .font(LibraryFonts.date)
                    .foregroundStyle(Theme.accentText)
            case .synced, nil:
                EmptyView()
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var title: String { note.preview?.title ?? NotePreview.untitled }
    private var preview: String { note.preview?.preview ?? "" }
}

/// A note whose ciphertext would not open, as the web's locked card says it. It has no
/// title, no preview and nothing to open.
struct LockedNoteRow: View {
    let note: LibraryNote
    let now: Date
    let onRetry: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock")
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(LibraryCopy.lockedTitle)
                    .font(LibraryFonts.rowTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(LibraryCopy.lockedBody)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(LibraryCopy.retry, action: onRetry)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.accentText)
                    .underline()
                    .buttonStyle(.borderless)
                if let date = note.shownDate {
                    Text(LibraryCopy.lockedSaved(LibraryTime.relative(date, now: now)))
                        .font(LibraryFonts.tag)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LibraryCopy.lockedAccessibilityLabel)
    }
}

struct LibraryLoadingView: View {
    var body: some View {
        VStack(spacing: 16) {
            ProgressView().tint(Theme.accent)
            Text(LibraryCopy.loading)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// The empty state and the error state: a heading, a line, and maybe one action.
struct LibraryMessageView: View {
    let title: String
    let message: String
    let isError: Bool
    var showsLogo = false
    let action: (String, () -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            if showsLogo {
                LogoMark()
                    .frame(width: 56, height: 56)
                    .padding(.bottom, 12)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(SessionFonts.title)
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(SessionFonts.body)
                .foregroundStyle(isError ? Theme.textSecondary : Theme.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                SessionPrimaryButton(title: action.0, action: action.1)
                    .frame(maxWidth: 260)
                    .padding(.top, 12)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Pull to refresh on a view that is not a list: the empty library, a failed load,
    /// search with no match, the empty trash. The spinner stays until `onLoad` returns.
    func refreshableScroll(_ onLoad: @escaping () async -> Void) -> some View {
        GeometryReader { proxy in
            ScrollView {
                self.frame(minHeight: proxy.size.height)
            }
            .refreshable { await onLoad() }
        }
    }
}

private extension View {
    /// The space round a list section in points, or the system's own for nil.
    @ViewBuilder func sectionSpacing(_ points: CGFloat?) -> some View {
        if let points { listSectionSpacing(points) } else { self }
    }
}
