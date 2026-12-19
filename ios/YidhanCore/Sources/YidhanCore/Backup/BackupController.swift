import Foundation
import Observation

/// The words of the backup screens. Where the web has words for the same thing they are
/// the web's (`BackupPassphraseModal.tsx`, `LettingGoModal.tsx`, `useImport.ts`).
public enum BackupCopy {
    public static let sectionTitle = "Encrypted backup"
    public static let createAction = "Encrypted backup (.yidhan)"
    public static let hint = "Every note, encrypted with a passphrase you choose. It restores here or on the web."
    public static let hintWithRestore = "Every note, encrypted with a passphrase you choose. It restores here or on the web. A restore adds notes and never replaces any."
    public static let restoreAction = "Restore a backup"
    /// Shorter than the web's ("Choose a backup passphrase" and four sentences): on a
    /// phone, with the keyboard up, the web's words pushed the second field out of view.
    /// The two facts stay: it is not the account passphrase, and it cannot be recovered.
    public static let createTitle = "Choose a passphrase"
    public static let createBody = "Separate from your account passphrase. We cannot recover it: if you lose it, the backup cannot be opened."
    public static let passphraseLabel = "Backup passphrase"
    public static let confirmLabel = "Confirm backup passphrase"
    public static let mismatch = "The two passphrases do not match."
    public static let create = "Encrypt backup"
    public static let creating = "Encrypting\u{2026}"
    public static let share = "Share"
    public static let cancel = "Cancel"
    public static let failed = "Failed to create the encrypted backup. Please try again."
    public static let encryptedNote = "Encrypted with your backup passphrase. Keep it somewhere safe: without it the backup cannot be opened."

    /// "12 notes, in 1 file."
    public static func summary(_ export: LibraryExport) -> String {
        ExportCopy.summary(export)
    }

    public static let split = "The web restores up to 1,000 notes or 10 MB per file, so the backup is split. Restore each file, with the same passphrase."

    /// Every sentence the summary shows, in order.
    public static func lines(_ export: LibraryExport) -> [String] {
        guard !export.isEmpty else {
            return [ExportCopy.nothingToExport] + (export.lockedCount > 0 ? [ExportCopy.omitted(export.lockedCount)] : [])
        }
        var lines = [summary(export)]
        if export.files.count > 1 { lines.append(split) }
        if export.lockedCount > 0 { lines.append(ExportCopy.omitted(export.lockedCount)) }
        if export.oversizedCount > 0 { lines.append(ExportCopy.oversized(export.oversizedCount)) }
        lines.append(encryptedNote)
        return lines
    }

    /// The line under the first field, as the web's: the strength once something is
    /// typed, the minimum before.
    public static func strengthHint(_ passphrase: String) -> String {
        guard let strength = PassphrasePolicy.strength(of: passphrase) else {
            return "At least \(PassphrasePolicy.minimumUTF16Count) characters."
        }
        return "Strength: \(strength.label.rawValue)"
    }

    /// Why a new backup passphrase is refused: the web's policy, then the match.
    public static func passphraseProblem(_ passphrase: String, confirmation: String) -> String? {
        if let violation = PassphrasePolicy.validate(passphrase) { return violation.message }
        if passphrase != confirmation { return mismatch }
        return nil
    }
}

/// Makes one encrypted backup of the library that is open, in memory, and holds its
/// files until they are shared or dropped (173-1).
///
/// Like `ExportController`: it stops, and its files are dropped, as soon as the library
/// leaves `.loaded` (lock, auto-lock, sign-out, a new sign-in, a read that failed
/// closed). A result that arrives after the library changed is thrown away. Nothing is
/// written to disk: the files go to the share sheet as data, and the only bytes ever
/// held are sealed ones. The passphrase is passed to the work and never stored.
@MainActor
@Observable
public final class BackupController {
    public enum State: Equatable, Sendable {
        case idle
        case preparing
        case ready(LibraryExport)
        /// The backup could not be made. Nothing is held.
        case failed(String)
    }

    public private(set) var state: State = .idle

    typealias Build = @Sendable (_ notes: [LibraryNote], _ passphrase: String, _ exportedAt: Date, _ isCancelled: () -> Bool) throws -> LibraryExport

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let build: Build
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastTask: Task<Void, Never>?
    @ObservationIgnored private var run = 0

    public convenience init(library: Library, now: @escaping @MainActor () -> Date = { Date() }, timeZone: TimeZone = .current) {
        self.init(library: library, now: now) { notes, passphrase, exportedAt, isCancelled in
            try AccountBackupWriter.write(notes, passphrase: passphrase, exportedAt: exportedAt, timeZone: timeZone, isCancelled: isCancelled)
        }
    }

    init(library: Library, now: @escaping @MainActor () -> Date, build: @escaping Build) {
        self.library = library
        self.now = now
        self.build = build
        watchLibrary()
    }

    public var files: [ExportFile] {
        if case .ready(let export) = state { return export.files }
        return []
    }

    /// Starts a backup of the notes on screen. Returns the reason when the passphrase is
    /// refused (the web's policy, then the match); nothing starts then. Does nothing
    /// unless the library is loaded.
    @discardableResult
    public func start(passphrase: String, confirmation: String) -> String? {
        if let problem = BackupCopy.passphraseProblem(passphrase, confirmation: confirmation) { return problem }
        stop()
        guard case .loaded(let notes, _) = library.state else { return nil }
        run += 1
        let started = run
        let generation = library.generation
        let exportedAt = now()
        let build = self.build
        state = .preparing
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> Result<LibraryExport, Error> in
                Result { try build(notes, passphrase, exportedAt) { Task.isCancelled } }
            }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, self.run == started, !Task.isCancelled else { return }
            guard self.library.generation == generation, case .loaded = self.library.state else {
                self.stop()
                return
            }
            switch result {
            case .success(let export): self.state = .ready(export)
            case .failure(is CancellationError): self.state = .idle
            case .failure: self.state = .failed(BackupCopy.failed)
            }
            self.task = nil
        }
        lastTask = task
        return nil
    }

    /// Drops the backup: a running one stops, finished files are let go.
    public func stop() {
        run += 1
        task?.cancel()
        task = nil
        state = .idle
    }

    func waitForRun() async {
        await lastTask?.value
    }

    private func watchLibrary() {
        withObservationTracking {
            _ = library.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .loaded = self.library.state {} else if self.state != .idle {
                    self.stop()
                }
                self.watchLibrary()
            }
        }
    }
}
