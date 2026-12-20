import Foundation
import Observation

/// The words of the export. The action, the warning and the omitted-notes sentence are
/// the web's (`Header.tsx`, `describeOmittedNotes` in `exportImport.ts`).
public enum ExportCopy {
    public static let action = "Export (JSON)"
    public static let markdownAction = "Export (Markdown)"
    /// The web's toast when its Markdown export fails (`useImport.ts`).
    public static let markdownFailed = "Could not save the Markdown export"
    public static let failed = "Could not save the export"
    public static let notEncrypted = "Exported files are not encrypted."
    public static let preparing = "Preparing your export"
    public static let share = "Share"
    public static let cancel = "Cancel"
    public static let nothingToExport = "There are no notes to export."

    /// "12 notes, in 1 file."
    public static func summary(_ export: LibraryExport) -> String {
        let notes = export.noteCount == 1 ? "1 note" : "\(export.noteCount.formatted()) notes"
        let files = export.files.count == 1 ? "1 file" : "\(export.files.count) files"
        return "\(notes), in \(files)."
    }

    /// Why a library is split, said once when it is.
    public static let split = "The web imports up to 1,000 notes or 10 MB per file, so the export is split. Import each file."

    /// `describeOmittedNotes`, word for word. Empty when nothing was left out.
    public static func omitted(_ count: Int) -> String {
        if count <= 0 { return "" }
        return count == 1
            ? "1 note could not be included — it could not be opened on this device."
            : "\(count.formatted()) notes could not be included — they could not be opened on this device."
    }

    public static func oversized(_ count: Int) -> String {
        count == 1
            ? "1 note is larger than 10 MB. The web cannot import the file that holds it."
            : "\(count.formatted()) notes are larger than 10 MB. The web cannot import the files that hold them."
    }

    /// Why a Markdown export is split. The web's import has no note limit for Markdown.
    public static let markdownSplit = "The web imports up to 10 MB per file, so the export is split. Import each file."

    /// Every sentence the summary shows, in order.
    public static func lines(_ export: LibraryExport, format: ExportFormat = .json) -> [String] {
        guard !export.isEmpty else {
            return [nothingToExport] + (export.lockedCount > 0 ? [omitted(export.lockedCount)] : [])
        }
        var lines = [summary(export)]
        if export.files.count > 1 { lines.append(format == .markdown ? markdownSplit : split) }
        if export.lockedCount > 0 { lines.append(omitted(export.lockedCount)) }
        if export.oversizedCount > 0 { lines.append(oversized(export.oversizedCount)) }
        lines.append(notEncrypted)
        return lines
    }
}

/// The two plain exports the web offers.
public enum ExportFormat: Equatable, Sendable {
    /// Library JSON v1 (`LibraryExporter`).
    case json
    /// One Markdown file (`MarkdownExporter`).
    case markdown

    public var action: String { self == .json ? ExportCopy.action : ExportCopy.markdownAction }
    public var failure: String { self == .json ? ExportCopy.failed : ExportCopy.markdownFailed }
}

/// Runs one export of the library that is open, in memory, and holds its files until
/// they are shared or dropped.
///
/// The export stops, and its files are dropped, as soon as the library leaves `.loaded`:
/// lock, auto-lock, sign-out, a new sign-in, or a read that failed closed. A result that
/// arrives after the library changed is thrown away. Nothing is written to disk here: the
/// files go to the share sheet as data.
@MainActor
@Observable
public final class ExportController {
    public enum State: Equatable, Sendable {
        case idle
        case preparing
        /// The files, and the counts the summary shows. `files` may be empty: only locked
        /// notes, or none at all.
        case ready(LibraryExport)
        /// The export could not be made. Nothing is held.
        case failed(String)
    }

    public private(set) var state: State = .idle

    /// Builds the export. Off the main actor; checks the closure it is given for
    /// cancellation.
    typealias Build = @Sendable (_ notes: [LibraryNote], _ exportedAt: Date, _ isCancelled: () -> Bool) throws -> LibraryExport

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let build: Build
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The last run, kept after `stop()` so a test can wait for its work to end.
    @ObservationIgnored private var lastTask: Task<Void, Never>?
    @ObservationIgnored private var run = 0

    public convenience init(library: Library, format: ExportFormat = .json, now: @escaping @MainActor () -> Date = { Date() }, timeZone: TimeZone = .current) {
        self.init(library: library, format: format, now: now) { notes, exportedAt, isCancelled in
            switch format {
            case .json: try LibraryExporter.export(notes, exportedAt: exportedAt, timeZone: timeZone, isCancelled: isCancelled)
            case .markdown: try MarkdownExporter.export(notes, exportedAt: exportedAt, timeZone: timeZone, isCancelled: isCancelled)
            }
        }
    }

    init(library: Library, format: ExportFormat = .json, now: @escaping @MainActor () -> Date, build: @escaping Build) {
        self.library = library
        self.format = format
        self.now = now
        self.build = build
        watchLibrary()
    }

    public let format: ExportFormat

    /// The files to share. Empty unless ready.
    public var files: [ExportFile] {
        if case .ready(let export) = state { return export.files }
        return []
    }

    /// Starts an export of the notes on screen. Does nothing unless the library is loaded.
    public func prepare() {
        stop()
        guard case .loaded(let notes, _) = library.state else { return }
        run += 1
        let started = run
        // A clear (lock, sign-out) drops the result; a sync refresh does not. The export
        // holds the notes as they were when it was asked for, as the web's does.
        let clears = library.clears
        let exportedAt = now()
        let build = self.build
        state = .preparing
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> Result<LibraryExport, Error> in
                Result { try build(notes, exportedAt) { Task.isCancelled } }
            }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, self.run == started, !Task.isCancelled else { return }
            // The library was cleared while it ran: drop the result.
            guard self.library.clears == clears, case .loaded = self.library.state else {
                self.stop()
                return
            }
            switch result {
            case .success(let export): self.state = .ready(export)
            case .failure(is CancellationError): self.state = .idle
            // Said, never silent: an export that fails without a word is the one outcome
            // a copy of the notes must never have.
            case .failure: self.state = .failed(self.format.failure)
            }
            self.task = nil
        }
        lastTask = task
    }

    /// Drops the export: a running one stops, finished files are let go.
    public func stop() {
        run += 1
        task?.cancel()
        task = nil
        state = .idle
    }

    /// Waits until the last export's work has ended, stopped or not. For tests.
    func waitForRun() async {
        await lastTask?.value
    }

    /// Stops the export whenever the library leaves `.loaded`. Re-arms after each change.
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
