#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only way to show the conflict screen. Compiled out of release builds. Every
/// title and body is made up; nothing is decrypted and nothing is saved.
///
///     xcrun simctl launch booted com.yidhan.app -ConflictGallery content
///
/// Screens: content (both versions open), same-words (the words match), locked-other
/// (the other device's version will not open here), locked-mine (this device's version
/// will not open), deleted (edited here, deleted on another device), failed (a resolve
/// that threw).
struct ConflictGallery: View {
    let state: String

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-ConflictGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static let noteId = LowercaseUUID("e0000000-0000-4000-8000-0000000168a4")!
    private static let mine = NoteConflictVersion.opened(
        title: "Fake garden plan",
        content: "<p>Plant the tomatoes along the south fence.</p><p>Water every second morning.</p><p>Ask about the shared compost bin.</p>"
    )
    private static let theirs = NoteConflictVersion.opened(
        title: "Fake garden plan",
        content: "<p>Plant the tomatoes along the south fence.</p><p>Water every morning in July.</p>"
    )
    private static let editedAt: Int64 = 1_797_000_000_000
    private static let serverAt: Int64 = 1_796_990_000_000

    var body: some View {
        switch state {
        case "content": screen(local: Self.mine, server: Self.theirs)
        case "same-words": screen(local: Self.mine, server: Self.mine)
        case "locked-other": screen(local: Self.mine, server: .locked)
        case "locked-mine": screen(local: .locked, server: Self.theirs)
        case "deleted": screen(local: Self.mine, server: .deleted)
        case "failed": screen(local: Self.mine, server: Self.theirs, fails: true)
        default: Text("Unknown gallery state: \(state)")
        }
    }

    private func screen(local: NoteConflictVersion, server: NoteConflictVersion, fails: Bool = false) -> some View {
        ConflictScreen(
            preview: NoteConflictPreview(
                noteId: Self.noteId, local: local, server: server,
                localEditedAt: Self.editedAt, serverUpdatedAt: server == .deleted ? nil : Self.serverAt
            ).showing(NoteConflictToken(
                serverDeleted: server == .deleted, serverUpdatedAtRaw: nil, serverContentHash: nil,
                localContentHash: "fake", localUpdatedAt: Self.editedAt, localSyncStatus: "conflict"
            )),
            onResolve: { _, _ in
                try await Task.sleep(for: .milliseconds(400))
                if fails { throw CancellationError() }
            },
            onDismiss: {}
        )
    }
}
#endif
