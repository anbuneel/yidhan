import SwiftUI
import YidhanCore
import YidhanStore

// Pin, tags, trash and delete on screen (172-1). The rules are in `NoteActions` and the
// store, where `swift test` reaches them. Every control that writes appears only when
// the test account's sync session is open: it takes a `NoteActions`, and only that
// session makes one. The tag filter reads only, so every account has it.

// MARK: The tag filter

/// What the library's tag filter shows and does. Read-only accounts get no add or edit.
struct LibraryTagFilter {
    let tags: [LibraryTag]
    let selected: [String]
    /// The notes the filter lets through. The library's search runs over these.
    let visibleNotes: [LibraryNote]
    let toggle: (String) -> Void
    let clear: () -> Void
    /// Drops selected tags that no longer exist.
    let prune: (Set<String>) -> Void
    var onAddTag: (() -> Void)?
    var onEditTag: ((LibraryTag) -> Void)?

    var isActive: Bool { !selected.isEmpty }

    /// The selected tags' names, for "Nothing in Journal and Work matches …".
    var scope: String {
        TagFilter.scope(selected.compactMap { id in tags.first { $0.id == id }?.name })
    }
}

/// The web's tag filter bar on a phone: "All notes", then each tag. Tags are words, not
/// chips (`DESIGN.md`, Tags): no fill, border or capsule. The active filter is the only
/// coloured item, in the accent text colour with an underline. A long press on a tag
/// edits it, for the test account.
struct TagFilterBar: View {
    let filter: LibraryTagFilter

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                word(TagCopy.allNotes, selected: !filter.isActive, action: filter.clear)
                    .accessibilityIdentifier("tag-filter-all")
                ForEach(filter.tags, id: \.id) { tag in
                    word(tag.name, selected: filter.selected.contains(tag.id)) { filter.toggle(tag.id) }
                        .contextMenu {
                            if let onEdit = filter.onEditTag {
                                Button(TagCopy.editTag, systemImage: "pencil") { onEdit(tag) }
                            }
                        }
                }
                if let onAdd = filter.onAddTag {
                    Button(action: onAdd) {
                        Text(verbatim: TagCopy.addFilterTag)
                            .font(LibraryFonts.filterAdd)
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 4)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(TagCopy.newTag)
                    .accessibilityIdentifier("tag-filter-add")
                }
            }
            .padding(.leading, Self.leadingFade)
            .padding(.trailing, Self.trailingFade)
        }
        // The words fade out at the edges, so a row that scrolls shows it does. At rest the
        // first word sits past the leading fade, and scrolled to the end the last one
        // clears the trailing fade, so a fade only ever covers words that are off screen.
        // The page colour goes on after the mask and stays solid.
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: Self.leadingFade)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: Self.trailingFade)
            }
        }
        .background(Theme.bgPrimary)
    }

    private static let leadingFade: CGFloat = 16
    private static let trailingFade: CGFloat = 32

    private func word(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // A tag name is plain text, never markup.
            Text(verbatim: title)
                .font(LibraryFonts.filterTag)
                .foregroundStyle(selected ? Theme.accentText : Theme.textSecondary)
                // The web's underline sits 6px under the baseline; Text.underline has no
                // offset, so the line is drawn below the text instead.
                .overlay(alignment: .bottom) {
                    if selected {
                        Rectangle()
                            .fill(Theme.accentText)
                            .frame(height: 1)
                            .offset(y: 4)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: Library rows

/// Pin and delete on a library row: a swipe to delete, and both in the long-press menu.
/// Only for the test account, and never on a locked row (the web's locked card has
/// neither). The web has no swipe to pin.
struct NoteRowActions: ViewModifier {
    let note: LibraryNote
    let actions: NoteActions?

    func body(content: Content) -> some View {
        if let actions, NoteActions.offersActions(for: note) {
            content
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(NoteActionCopy.delete, systemImage: "trash", role: .destructive) { actions.moveToTrash(note) }
                }
                .contextMenu {
                    Button(note.pinned ? NoteActionCopy.unpin : NoteActionCopy.pin, systemImage: note.pinned ? "bookmark.slash" : "bookmark") {
                        actions.setPinned(note, !note.pinned)
                    }
                    Divider()
                    Button(NoteActionCopy.delete, systemImage: "trash", role: .destructive) { actions.moveToTrash(note) }
                }
        } else {
            content
        }
    }
}

extension View {
    func noteRowActions(_ note: LibraryNote, _ actions: NoteActions?) -> some View {
        modifier(NoteRowActions(note: note, actions: actions))
    }
}

/// The line after an action, with Undo after a trash. It goes after a few seconds.
struct NoteActionNotice: View {
    let actions: NoteActions

    var body: some View {
        if let notice = actions.notice {
            HStack(spacing: 16) {
                Text(verbatim: notice.text)
                    .font(SessionFonts.notice)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let undo = notice.undo {
                    Button(NoteActionCopy.undo) { actions.undoTrash(undo) }
                        .font(SessionFonts.notice)
                        .foregroundStyle(Theme.accentText)
                        .accessibilityIdentifier("notice-undo")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 440)
            .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.glassBorder))
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("note-action-notice")
            .task(id: notice.id) {
                try? await Task.sleep(for: .seconds(notice.undo == nil ? 4 : 6))
                guard !Task.isCancelled else { return }
                actions.dismissNotice(notice.id)
            }
        }
    }
}

// MARK: The note screen

/// The note screen's menu: pin, tags, and delete last.
struct NoteActionsMenu: View {
    let actions: NoteActions
    let noteId: LowercaseUUID
    let pinned: Bool
    let onTags: () -> Void

    var body: some View {
        Menu {
            Button(pinned ? NoteActionCopy.unpin : NoteActionCopy.pin, systemImage: pinned ? "bookmark.slash" : "bookmark") {
                actions.setPinned(noteId: noteId, pinned: !pinned)
            }
            Button(TagCopy.tags, systemImage: "tag", action: onTags)
            Divider()
            Button(NoteActionCopy.delete, systemImage: "trash", role: .destructive) {
                actions.moveToTrash(noteId: noteId)
            }
        } label: {
            Label(NoteActionCopy.noteActions, systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("note-actions")
    }
}

/// Over a note trashed or deleted on another device while this screen held unsaved
/// words. The screen stays; a trashed note can be restored from here.
struct RemovedElsewhereBanner: View {
    let inTrash: Bool
    let onRestore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: inTrash ? NoteActionCopy.movedElsewhere : NoteActionCopy.deletedElsewhere)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if inTrash {
                Button(NoteActionCopy.restore, action: onRestore)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.accentText)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("removed-elsewhere-restore")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(Theme.bgSecondary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("removed-elsewhere")
    }
}

/// The note's tags, under the title. Tapping it opens the tag picker.
struct NoteTagLine: View {
    let tags: [LibraryTag]
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(verbatim: tags.isEmpty ? TagCopy.addTag : TagCopy.line(tags))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(LibraryFonts.date)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // 26pt of the page for a 44pt target: it reaches over the title's last line and
        // the space above the text, and sits in front of both.
        .padding(.vertical, -9)
        .zIndex(1)
        .accessibilityLabel(tags.isEmpty ? TagCopy.addTag : "\(TagCopy.tags): \(TagCopy.line(tags))")
        .accessibilityIdentifier("note-tags")
    }
}

/// Which tags a note has: tap to add or take off. "Create new tag" opens the editor.
struct TagPickerSheet: View {
    let actions: NoteActions
    let noteId: LowercaseUUID
    @State private var editing: TagEditorSheet.Mode?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if actions.tags.isEmpty {
                    Text(TagCopy.noTags)
                        .font(LibraryFonts.hint)
                        .foregroundStyle(Theme.textTertiary)
                        .listRowBackground(Theme.bgPrimary)
                }
                let on = Set(actions.tags(ofNote: noteId).map(\.id))
                ForEach(actions.tags, id: \.id) { tag in
                    Button { actions.toggleTag(tag.id, onNote: noteId) } label: {
                        HStack {
                            Text(verbatim: tag.name)
                                .font(LibraryFonts.tagRow)
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            if on.contains(tag.id) {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                    }
                    .accessibilityAddTraits(on.contains(tag.id) ? .isSelected : [])
                    .listRowBackground(Theme.bgPrimary)
                }
                Button(TagCopy.createNew, systemImage: "plus") { editing = .create(attachTo: noteId) }
                    .foregroundStyle(Theme.accentText)
                    .listRowBackground(Theme.bgPrimary)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.bgPrimary)
            .navigationTitle(TagCopy.tags)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(TagCopy.done) { dismiss() } }
            }
        }
        .sheet(item: $editing) { mode in TagEditorSheet(actions: actions, mode: mode).privacyCover() }
        .presentationDetents([.medium, .large])
    }
}

/// The web's tag modal: a name, Create or Save, and Delete for a tag that exists. The
/// name rule is checked before anything is written; its message shows under the field.
struct TagEditorSheet: View {
    enum Mode: Identifiable {
        case create(attachTo: LowercaseUUID?)
        case edit(LibraryTag)

        var id: String {
            switch self {
            case .create(let note): "create-\(note?.value ?? "")"
            case .edit(let tag): "edit-\(tag.id)"
            }
        }
    }

    let actions: NoteActions
    let mode: Mode
    @State private var name = ""
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            // The page, not a stock form: the name in the app's input, its message under
            // it, and Delete as plain destructive text (`DESIGN.md`, iOS, Sheets).
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField(TagCopy.namePlaceholder, text: $name)
                        .font(SessionFonts.field)
                        .foregroundStyle(Theme.textPrimary)
                        .tint(Theme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .background(Theme.bgPrimary, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.inputBorder))
                        .focused($focused)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityLabel(TagCopy.namePlaceholder)
                        .accessibilityIdentifier("tag-name")
                    if let error {
                        Text(verbatim: error)
                            .font(SessionFonts.notice)
                            .foregroundStyle(Theme.error)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("tag-name-error")
                    }
                    if case .edit(let tag) = mode {
                        Button(TagCopy.delete, role: .destructive) {
                            if actions.deleteTag(tag) { dismiss() } else { error = TagCopy.deleteFailed }
                        }
                        .font(SessionFonts.quietButton)
                        .foregroundStyle(Theme.destructive)
                        .frame(minHeight: 44)
                        .padding(.top, 12)
                        .accessibilityIdentifier("tag-delete")
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 16)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bgPrimary)
            .navigationTitle(isCreate ? TagCopy.newTag : TagCopy.editTag)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(TagCopy.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCreate ? TagCopy.create : TagCopy.save, action: save)
                        .accessibilityIdentifier("tag-save")
                }
            }
        }
        .onAppear {
            if case .edit(let tag) = mode { name = tag.name }
            focused = true
        }
        .onChange(of: name) { error = nil }
        .presentationDetents([.medium])
    }

    private var isCreate: Bool {
        if case .create = mode { return true }
        return false
    }

    private func save() {
        switch mode {
        case .create(let note):
            switch actions.createTag(named: name) {
            case .success(let tag):
                if let note { actions.toggleTag(tag.id, onNote: note) }
                dismiss()
            case .failure(let failure):
                error = failure.message
            }
        case .edit(let tag):
            switch actions.renameTag(tag, to: name) {
            case .success: dismiss()
            case .failure(let failure): error = failure.message
            }
        }
    }
}

// MARK: Faded notes

/// The web's faded notes view: deleted notes for 30 days, newest first, each with
/// Restore and Delete permanently, and Delete all. Notes past 30 days are not shown;
/// nothing here deletes them on its own.
struct FadedNotesScreen: View {
    let actions: NoteActions
    let now: Date
    /// The gallery's delete question, for a screenshot.
    var asksToDeleteFirst = false
    @State private var deleting: FadedNote?
    /// The notes "Delete all" asked about, taken when it was tapped. Only these go.
    @State private var deletingAll: [LowercaseUUID]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.bgPrimary)
                .navigationTitle(NoteActionCopy.fadedTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(TagCopy.done) { dismiss() } }
                    if case .loaded(let notes) = actions.faded, !notes.isEmpty {
                        ToolbarItem(placement: .primaryAction) {
                            Button(NoteActionCopy.deleteAll, role: .destructive) { deletingAll = actions.deleteAllCandidates }
                                .disabled(actions.deleteAllCandidates.isEmpty)
                                .foregroundStyle(Theme.destructive)
                                .accessibilityIdentifier("faded-delete-all")
                        }
                    }
                }
                .overlay(alignment: .bottom) { NoteActionNotice(actions: actions) }
        }
        .onAppear {
            actions.loadFaded()
            if asksToDeleteFirst, case .loaded(let notes) = actions.faded { deleting = notes.first }
        }
        .onDisappear { actions.closeFaded() }
        .onChange(of: actions.session.revision) { actions.storeChanged() }
        .alert(NoteActionCopy.deletePermanentlyQuestion, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { note in
            Button(NoteActionCopy.deletePermanently, role: .destructive) { actions.deletePermanently(note) }
            Button(NoteActionCopy.cancel, role: .cancel) {}
        } message: { _ in
            Text(NoteActionCopy.cannotBeUndone)
        }
        .alert(NoteActionCopy.deleteAllQuestion, isPresented: Binding(get: { deletingAll != nil }, set: { if !$0 { deletingAll = nil } }), presenting: deletingAll) { ids in
            Button(NoteActionCopy.deleteAll, role: .destructive) { actions.deleteAllFaded(ids) }
            Button(NoteActionCopy.cancel, role: .cancel) {}
        } message: { ids in
            Text(NoteActionCopy.deleteAllMessage(count: ids.count))
        }
    }

    @ViewBuilder private var content: some View {
        switch actions.faded {
        case .idle:
            LibraryLoadingView()
        case .failed:
            LibraryMessageView(title: NoteActionCopy.fadedTitle, message: NoteActionCopy.loadFailed, isError: true, action: nil)
                .refreshableScroll(refresh)
        case .loaded(let notes) where notes.isEmpty:
            LibraryMessageView(title: NoteActionCopy.fadedEmptyTitle, message: NoteActionCopy.fadedEmptyBody, isError: false, action: nil)
                .refreshableScroll(refresh)
        case .loaded(let notes):
            List {
                Text(NoteActionCopy.fadedIntro)
                    .font(LibraryFonts.hint)
                    .foregroundStyle(Theme.textSecondary)
                    .listRowBackground(Theme.bgPrimary)
                ForEach(notes) { faded in
                    FadedNoteRow(faded: faded, now: now, onRestore: { actions.restore(faded) }, onDelete: { deleting = faded })
                        .listRowBackground(Theme.bgPrimary)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .listRowSeparatorTint(Theme.glassBorder)
            .refreshable { await refresh() }
        }
    }

    /// Pull to refresh: one full sync, joined if one runs (`NoteActions.refreshFaded`).
    private func refresh() async {
        await actions.refreshFaded()
    }
}

private struct FadedNoteRow: View {
    let faded: FadedNote
    let now: Date
    let onRestore: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if faded.note.decryptionFailed {
                Label(LibraryCopy.lockedTitle, systemImage: "lock")
                    .font(LibraryFonts.rowTitle)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text(verbatim: faded.note.preview?.title ?? NotePreview.untitled)
                    .font(LibraryFonts.rowTitle)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                if let preview = faded.note.preview?.preview, !preview.isEmpty {
                    Text(verbatim: preview)
                        .font(LibraryFonts.preview)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            Text(verbatim: NoteActionCopy.countdown(daysRemaining: FadedNoteRetention.daysRemaining(deletedAt: faded.deletedAt, now: now)))
                .font(LibraryFonts.date)
                .foregroundStyle(Theme.textSecondary)
            let inConflict = faded.note.syncState == .conflict
            if inConflict {
                Text(NoteActionCopy.restoreToChoose)
                    .font(LibraryFonts.date)
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 20) {
                Button(NoteActionCopy.restore, action: onRestore)
                    .foregroundStyle(Theme.accentText)
                    .accessibilityIdentifier("faded-restore")
                // Not over a version the reader may never have seen.
                if !inConflict {
                    Button(NoteActionCopy.deletePermanently, action: onDelete)
                        .foregroundStyle(Theme.destructive)
                        .accessibilityIdentifier("faded-delete")
                }
            }
            .font(LibraryFonts.hint)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}
