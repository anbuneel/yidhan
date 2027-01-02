#if DEBUG
import SwiftUI
// Testable: the backup states build with smaller limits, and the restore states run the
// real restorer over `SyncLab`'s in-memory server. Debug builds only.
@testable import YidhanCore
@testable import YidhanStore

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
/// Backups (173-1), made for real in memory with Argon2id, so each takes a second or two:
/// backup-passphrase (the passphrase sheet), backup-weak (refused, with the web's words),
/// backup-mismatch, backup-ready (the summary, a locked note left out), backup-split (two
/// notes a file, to show the split), backup-share (the share sheet). The restore runs the
/// real `BackupRestorer` over `SyncLab`'s in-memory server, on a backup of the made-up
/// notes sealed with "Fake gallery backup 42": restore (the row), restore-passphrase,
/// restore-wrong, restore-review, restore-done, restore-not-a-backup, restore-too-large.
/// Markdown and the full backup (173-2), built for real in memory over the made-up notes:
/// markdown (the summary, a locked note left out), markdown-share (the share sheet),
/// markdown-share-then-lock, full-backup (the summary, with its letters), full-backup-share,
/// full-backup-share-then-lock, full-backup-reading (waiting on the server),
/// full-backup-offline, full-backup-failed. An account with no note to export still gets
/// the file, as on the web: full-backup-empty (no notes: the summary and the share row),
/// full-backup-only-locked (one locked note, left out and counted, its letter
/// "Untitled"). The full backup's server read is a made-up answer here: nothing is sent.
/// "settings" shows the three export rows.
/// The recovery key (item 185): recovery-absent, recovery-present,
/// recovery-unreadable, recovery-unknown (the Settings row), and the sheet: recovery-kit-show,
/// recovery-kit-replace, recovery-kit-confirm, recovery-kit-not-saved, recovery-kit-offline.
struct SettingsGallery: View {
    let state: String
    let settings: AppSettings

    @State private var library: Library
    /// Made once, so a redraw does not start another backup.
    @State private var backup: BackupController?

    init(state: String, settings: AppSettings) {
        self.state = state
        self.settings = settings
        let library = Library()
        library.showForGallery(Self.notes(for: state))
        _library = State(initialValue: library)
        _backup = State(initialValue: Self.makeBackup(state, library: library))
    }
    private static let userId = LowercaseUUID("e0000000-0000-4000-8000-0000000000aa")!

    private static func notes(for state: String) -> [LibraryNote] {
        switch state {
        case "only-locked", "full-backup-only-locked": [LibraryFixtures.locked]
        case "full-backup-empty": []
        default: LibraryFixtures.notesWithLockedFirst
        }
    }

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
        case "markdown": screen(.markdown)
        case "markdown-share": screen(.markdownShare)
        case "markdown-share-then-lock":
            screen(.markdownShare)
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    library.clearForGallery()
                }
        case "full-backup": screen(.account)
        case "full-backup-share": screen(.accountShare)
        case "full-backup-share-then-lock":
            screen(.accountShare)
                .task {
                    try? await Task.sleep(for: .seconds(4))
                    library.clearForGallery()
                }
        case "full-backup-reading": screen(.account, accountExport: GalleryAccountReader(answer: .waiting))
        case "full-backup-offline": screen(.account, accountExport: GalleryAccountReader(answer: .offline))
        case "full-backup-failed": screen(.account, accountExport: GalleryAccountReader(answer: .failed))
        case "full-backup-empty": screen(.account, accountExport: GalleryAccountReader(answer: .noNotes))
        case "full-backup-only-locked": screen(.account, accountExport: GalleryAccountReader(answer: .onlyLocked))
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
        case "backup-passphrase", "backup-weak", "backup-mismatch":
            screen(.backupPassphrase)
                .environment(\.galleryBackupPassphrase, Self.galleryPassphrase(state))
        case "backup-ready", "backup-split":
            screen(.nothing, backup: backup)
        case "backup-share":
            screen(.backupShare, backup: backup)
        case let state where state.hasPrefix("restore"):
            RestoreGallery(state: state, settings: settings, library: library)
        case "recovery-absent": recovery(.absent)
        case "recovery-present": recovery(.present)
        case "recovery-unreadable": recovery(.unreadable)
        case "recovery-unknown": recovery(.unknown)
        case "recovery-kit-show": kit(.show)
        case "recovery-kit-replace": kit(.show, replaces: true)
        case "recovery-kit-confirm": kit(.confirm)
        case "recovery-kit-not-saved": kit(.confirm, error: RecoveryKitCopy.mayNotHaveSaved)
        case "recovery-kit-offline": kit(.failed, error: RecoveryKitCopy.offline)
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

    private func screen(
        _ start: SettingsScreen.Start,
        deletion: AccountDeletionModel? = nil,
        backup: BackupController? = nil,
        accountExport: GalleryAccountReader = GalleryAccountReader(answer: .ready)
    ) -> some View {
        SettingsScreen(settings: settings, library: library, userId: Self.userId, deletion: deletion, backup: backup, accountExport: accountExport, start: start) {}
    }

    private func recovery(_ state: RecoveryKeyState) -> some View {
        screen(.nothing)
            .environment(\.recoveryKeySetting, RecoveryKeySettingModel(state: state, isOutdated: false, kit: RecoveryKitModel.closedForGallery, refresh: {}))
    }

    private func kit(_ step: RecoveryKitModel.Step, error: String? = nil, replaces: Bool = false) -> some View {
        RecoveryKitSheet(kit: .forGallery(step: step, recoveryKey: SessionGallery.galleryKey, error: error, replacesKey: replaces))
    }

    static let backupPassphrase = "Fake gallery backup 42"

    private static func makeBackup(_ state: String, library: Library) -> BackupController? {
        let backup: BackupController
        switch state {
        case "backup-ready", "backup-share": backup = BackupController(library: library)
        case "backup-split": backup = splitBackup(library)
        default: return nil
        }
        backup.start(passphrase: backupPassphrase, confirmation: backupPassphrase)
        return backup
    }

    /// Two notes a file, so a few made-up notes show the split.
    private static func splitBackup(_ library: Library) -> BackupController {
        BackupController(library: library, now: { Date() }) { notes, passphrase, exportedAt, isCancelled in
            try AccountBackupWriter.write(
                notes, passphrase: passphrase, exportedAt: exportedAt, timeZone: .current,
                limits: AccountBackupWriter.Limits(maxNotes: 2, maxFileBytes: BackupRestore.maxFileByteCount),
                isCancelled: isCancelled
            )
        }
    }

    private static func galleryPassphrase(_ state: String) -> (String, String)? {
        switch state {
        case "backup-weak": ("short pass", "short pass")
        case "backup-mismatch": (backupPassphrase, "Fake gallery backup 43")
        default: nil
        }
    }

    private static let pending = AccountDeletionStatus(state: .pending, releaseAt: Date().addingTimeInterval(9 * 86_400 - 60), cancelledAt: nil)
    private static let passwordUser = DeletionIdentity(method: .password, email: "reader@example.com")
    private static let codeUser = DeletionIdentity(method: .emailCode(providerLabel: "Google"), email: "reader@example.com")

    private func sheet(_ step: AccountDeletionModel.Step, error: String? = nil, isWorking: Bool = false) -> some View {
        LettingGoSheet(deletion: .forGallery(step: step, error: error, isWorking: isWorking))
    }
}

/// The full backup's server read, answered without a server.
struct GalleryAccountReader: AccountExportReader {
    enum Answer { case ready, noNotes, onlyLocked, waiting, offline, failed }
    let answer: Answer

    func details(for userId: LowercaseUUID) async throws -> AccountExportDetails {
        switch answer {
        case .ready:
            let notes = LibraryFixtures.notes
            return AccountExportDetails(
                profile: AccountProfile(displayName: "Made-up Reader", email: "reader@example.com"),
                tags: [LibraryTag(id: "e0000000-0000-4000-8000-0000000000t1", name: "unused made-up tag", color: "plum")],
                shareLinks: notes.prefix(2).map {
                    AccountShareLink(noteId: $0.id.value, token: "ZmFrZS1nYWxsZXJ5LXRva2Vu", expiresAt: nil, createdAt: "2026-12-01T00:00:00+00:00")
                }
            )
        case .noNotes:
            return AccountExportDetails(
                profile: AccountProfile(displayName: "Made-up Reader", email: "reader@example.com"),
                tags: [LibraryTag(id: "e0000000-0000-4000-8000-0000000000t1", name: "unused made-up tag", color: "plum")],
                shareLinks: []
            )
        case .onlyLocked:
            return AccountExportDetails(
                profile: AccountProfile(displayName: "Made-up Reader", email: "reader@example.com"),
                tags: [],
                shareLinks: [
                    AccountShareLink(noteId: LibraryFixtures.locked.id.value, token: "ZmFrZS1nYWxsZXJ5LXRva2Vu", expiresAt: nil, createdAt: "2026-12-01T00:00:00+00:00")
                ]
            )
        case .waiting:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        case .offline: throw AccountExportFailure.offline
        case .failed: throw AccountExportFailure.server
        }
    }
}

/// The restore states: the real restorer over `SyncLab`, on a backup of the made-up notes.
private struct RestoreGallery: View {
    let state: String
    let settings: AppSettings
    let library: Library

    @State private var lab: SyncLab?
    @State private var restorer: BackupRestorer?

    var body: some View {
        Group {
            if let restorer {
                SettingsScreen(settings: settings, library: library, userId: nil, restorer: restorer) {}
            } else {
                ProgressView()
            }
        }
        .task { await prepare() }
    }

    private func prepare() async {
        guard let keys = try? await SyncLab.makeKeys() else { return }
        let lab = SyncLab(keys: keys)
        lab.unlock()
        await lab.session?.settle()
        guard let session = lab.session else { return }
        let holder = lab.holder
        let restorer = BackupRestorer(session: session, keys: { holder.keys }, keyHolder: holder)
        self.lab = lab
        let passphrase = SettingsGallery.backupPassphrase
        let file = try? await Task.detached {
            try AccountBackupWriter.write(
                LibraryFixtures.notesWithLockedFirst, passphrase: passphrase, exportedAt: Date(),
                timeZone: .current, isCancelled: { false }
            ).files.first
        }.value
        guard let file else { return }
        switch state {
        case "restore":
            break
        case "restore-not-a-backup":
            restorer.choose(fileName: "Fake photo.jpg", data: Data([0xFF, 0xD8, 0xFF, 0xE0]))
        case "restore-too-large":
            restorer.choose(fileName: "Fake large.yidhan", data: Data(count: BackupRestore.maxFileByteCount + 1))
        default:
            restorer.choose(fileName: file.name, data: file.data)
            if state == "restore-wrong" {
                restorer.open(passphrase: "Not the fake passphrase 1")
            } else if state == "restore-review" || state == "restore-done" {
                restorer.open(passphrase: passphrase)
            }
            await restorer.waitForRun()
            if state == "restore-done" {
                restorer.confirm()
                await restorer.waitForRun()
            }
        }
        self.restorer = restorer
    }
}

private struct GalleryBackupPassphraseKey: EnvironmentKey {
    static let defaultValue: (String, String)? = nil
}

extension EnvironmentValues {
    /// Typed into the backup passphrase sheet and submitted, for the gallery's refusals.
    var galleryBackupPassphrase: (String, String)? {
        get { self[GalleryBackupPassphraseKey.self] }
        set { self[GalleryBackupPassphraseKey.self] = newValue }
    }
}
#endif
