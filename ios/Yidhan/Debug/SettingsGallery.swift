#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only way to open the settings screen over made-up notes, for screenshots
/// without a server or keys. Compiled out of release builds. The export runs for real,
/// in memory, over `LibraryFixtures`.
///
///     xcrun simctl launch booted com.yidhan.app -SettingsGallery settings
///
/// The theme and text size come from the stored settings; a launch argument such as
/// `-yidhan-theme dark` or `-yidhan:editor:text-size large` sets them for one run.
///
/// States: settings, export (the summary, with a locked note), only-locked, share (the
/// share sheet), share-then-lock (the share sheet, then the library is cleared as a lock
/// clears it, which must close the sheet), reader (the reader at the stored text size).
/// Deletion (169-5): account (the Account section), account-pending, account-unavailable,
/// account-error, letting-go, reauth-password, reauth-password-error, reauth-refused,
/// reauth-working, reauth-code-send, reauth-code, reauth-code-not-sent. Nothing is sent:
/// the model's gateway refuses every call.
struct SettingsGallery: View {
    let state: String
    let settings: AppSettings

    @State private var library: Library

    init(state: String, settings: AppSettings) {
        self.state = state
        self.settings = settings
        let library = Library()
        library.showForGallery(state == "only-locked" ? [LibraryFixtures.locked] : LibraryFixtures.notesWithLockedFirst)
        _library = State(initialValue: library)
    }
    private static let userId = LowercaseUUID("e0000000-0000-4000-8000-0000000000aa")!

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SettingsGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    var body: some View {
        content
    }

    @ViewBuilder private var content: some View {
        switch state {
        case "settings": screen(.nothing)
        case "export", "only-locked": screen(.export)
        case "share": screen(.share)
        case "share-then-lock":
            screen(.share)
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    library.clearForGallery()
                }
        case "reader":
            LibraryScreen(
                state: .loaded(notes: LibraryFixtures.notes, refreshFailure: nil),
                isRefreshing: false,
                now: LibraryFixtures.now,
                noteForReading: { id in LibraryFixtures.notes.first { $0.id == id } },
                onLoad: {}, onLock: {}, onSignOut: {},
                search: library.search,
                initialPath: [LibraryFixtures.readerNoteId]
            )
        case "account":
            screen(.nothing, deletion: .forGallery())
        case "account-pending":
            screen(.nothing, deletion: .forGallery(status: .pending(Self.pending)))
        case "account-unavailable":
            screen(.nothing, deletion: .forGallery(status: .unavailable))
        case "account-error":
            screen(.nothing, deletion: .forGallery(error: DeletionCopy.offline))
        case "letting-go":
            sheet(.explain(releaseDate: Date().addingTimeInterval(14 * 86_400)))
        case "reauth-password":
            sheet(.confirm(Self.passwordUser, codeSent: false))
        case "reauth-password-error":
            sheet(.confirm(Self.passwordUser, codeSent: false), error: DeletionCopy.wrongSecret)
        case "reauth-refused":
            sheet(.confirm(Self.passwordUser, codeSent: false), error: DeletionCopy.confirmationRefused)
        case "reauth-working":
            sheet(.confirm(Self.passwordUser, codeSent: false), isWorking: true)
        case "reauth-code-send":
            sheet(.confirm(Self.codeUser, codeSent: false))
        case "reauth-code":
            sheet(.confirm(Self.codeUser, codeSent: true))
        case "reauth-code-not-sent":
            sheet(.confirm(Self.codeUser, codeSent: false), error: DeletionCopy.codeNotSent)
        default: Text(verbatim: "Unknown gallery state: \(state)")
        }
    }

    private func screen(_ start: SettingsScreen.Start, deletion: AccountDeletionModel? = nil) -> some View {
        SettingsScreen(settings: settings, library: library, userId: Self.userId, deletion: deletion, start: start) {}
    }

    private static let pending = AccountDeletionStatus(state: .pending, releaseAt: Date().addingTimeInterval(9 * 86_400 - 60), cancelledAt: nil)
    private static let passwordUser = DeletionIdentity(method: .password, email: "reader@example.com")
    private static let codeUser = DeletionIdentity(method: .emailCode(providerLabel: "Google"), email: "reader@example.com")

    private func sheet(_ step: AccountDeletionModel.Step, error: String? = nil, isWorking: Bool = false) -> some View {
        LettingGoSheet(deletion: .forGallery(step: step, error: error, isWorking: isWorking))
    }
}
#endif
