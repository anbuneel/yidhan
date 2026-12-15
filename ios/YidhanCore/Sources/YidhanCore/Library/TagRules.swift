import Foundation

/// What is wrong with a tag name, with the web's words (`TagModal.tsx`).
public enum TagNameProblem: Error, Equatable, Sendable {
    /// Empty, or only spaces.
    case empty
    /// More than 20 characters after trimming, counted as JavaScript counts them.
    case tooLong
    /// Another tag has this name, ignoring case.
    case duplicate

    public var message: String {
        switch self {
        case .empty: "Tag name is required"
        case .tooLong: "Tag name must be 20 characters or less"
        case .duplicate: "A tag with this name already exists"
        }
    }
}

/// The tag name rule, as the web enforces it before any write (`TagModal.tsx`,
/// `createTagOffline` and `updateTagOffline` in `offlineTags.ts`, `validateTagName` in
/// `tags.ts`):
///
/// - The name is trimmed with JavaScript's `trim`.
/// - 1 to 20 characters, counted in UTF-16 code units, as `String.length` counts them.
///   The server checks the same range.
/// - No other tag may have the same name after JavaScript's `toLowerCase`. The compare is
///   code unit for code unit, as `===` is: a composed and a decomposed name differ.
public enum TagNameRule {
    public static let maxLength = 20

    /// The trimmed name to store, or why it is refused. `excluding` is the tag being
    /// renamed: its own name does not count as a duplicate.
    public static func validate(_ name: String, existing: [LibraryTag], excluding tagId: String? = nil) -> Result<String, TagNameProblem> {
        let trimmed = SearchText.jsTrim(name)
        if trimmed.utf16.isEmpty { return .failure(.empty) }
        if trimmed.utf16.count > maxLength { return .failure(.tooLong) }
        let lowered = SearchText.lowercased(trimmed)
        let clash = existing.contains { tag in
            tag.id != tagId && SearchText.lowercased(tag.name).utf16.elementsEqual(lowered.utf16)
        }
        return clash ? .failure(.duplicate) : .success(trimmed)
    }
}

/// The stored colour of a new tag. The web no longer shows tag colours and has no
/// colour picker (`DESIGN.md`, Tags; `DECISIONS.md`, 2026-11-14): a new tag gets this
/// key, and a rename keeps the colour the tag already has.
public enum TagDefaults {
    public static let color = "stone"
}

/// The library's tag filter, as the web's (`useVisibleNoteSearch`): a note shows when it
/// has every selected tag. No selection shows every note.
public enum TagFilter {
    public static func matches(_ note: LibraryNote, selected: [String]) -> Bool {
        guard !selected.isEmpty else { return true }
        let ids = Set(note.tags.map(\.id))
        return selected.allSatisfy(ids.contains)
    }

    public static func apply(_ notes: [LibraryNote], selected: [String]) -> [LibraryNote] {
        guard !selected.isEmpty else { return notes }
        return notes.filter { matches($0, selected: selected) }
    }

    /// `formatTagList` in `ChapteredLibrary.tsx`: "Journal", "Journal and Work",
    /// "Journal, Work and Home".
    public static func scope(_ names: [String]) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}

/// The words of the tag screens: the web's tag dialog, tag control and filter row.
public enum TagCopy {
    public static let newTag = "New tag"
    public static let editTag = "Edit tag"
    public static let namePlaceholder = "Tag name"
    public static let create = "Create tag"
    public static let save = "Save changes"
    public static let delete = "Delete tag"
    public static let cancel = "Cancel"
    public static let saveFailed = "Failed to save tag. Please try again."
    public static let deleteFailed = "Failed to delete tag. Please try again."
    /// The note's tag control.
    public static let tags = "Tags"
    public static let addTag = "Add tag"
    public static let noTags = "No tags yet"
    public static let createNew = "Create new tag"
    /// The filter row.
    public static let allNotes = "All notes"
    public static let addFilterTag = "+ Tag"
    public static let done = "Done"

    /// The note's tags as one line, joined with a middle dot (`DESIGN.md`, Tags).
    public static func line(_ tags: [LibraryTag]) -> String {
        tags.map(\.name).joined(separator: " · ")
    }

    /// A card's tags: the first two names joined with " · ", then "+N" for the rest, as
    /// the web's card footer shows them (`TagBadgeList`, `maxDisplay` 2).
    public static func cardLine(_ tags: [LibraryTag]) -> String {
        let shown = tags.prefix(2).map(\.name).joined(separator: " · ")
        return tags.count > 2 ? "\(shown) +\(tags.count - 2)" : shown
    }

    /// The scoped empty search line (`ChapteredLibrary.tsx`).
    public static func nothingIn(_ scope: String, matches query: String) -> String {
        "Nothing in \(scope) matches \u{201C}\(SearchText.jsTrim(query))\u{201D}."
    }

    public static let searchAllNotes = "Search all notes"
}
