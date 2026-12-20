import Foundation
import Observation

// The account export (173-2): the web's "Full backup" (`exportFullAccountData` in
// `src/utils/exportImport.ts`, called by `LettingGoModal.tsx`), as a plain JSON file.
//
// It is the `.yidhan` backup's payload without the seal, with the three things the phone
// does not hold read from the server first:
//
// - `profile`: `{ displayName: user.user_metadata.full_name || null, email: user.email
//   || '' }`, from the signed-in session's user, as the web reads it from its auth
//   context. No request.
// - `shareLinks`: `fetchAllNoteShares` in `src/services/notes.ts`. Every `note_shares`
//   row of the user's that is not revoked, expired ones included, newest first. Each
//   link's `noteTitle` is the title of the library note with that id, or "Untitled"
//   (a locked note, a note in the trash, no title), as `exportFullAccountData` names it.
// - `tags`: every tag the account has, as the web lists its whole tag list. The phone
//   reads them from the server, and adds any tag an exported note carries that the
//   server does not have yet (a tag made on this phone, not synced).
//
// If that read fails, nothing is exported. The web writes `shareLinks: []` when its read
// fails; a file that looks complete and is not is worse than no file. The JSON export,
// which needs no connection, is beside it in settings.
//
// An account with no note to export (none, or every one locked) still gets the file, with
// an empty note list, as the web writes it. The JSON, Markdown and `.yidhan` exports
// write nothing then.

/// The account's name and email, as the web writes them.
public struct AccountProfile: Equatable, Sendable {
    /// `user_metadata.full_name`, or nil when it is missing or empty.
    public let displayName: String?
    /// `user.email`, or "".
    public let email: String

    public init(displayName: String?, email: String) {
        self.displayName = displayName
        self.email = email
    }
}

/// One `note_shares` row, as `fetchAllNoteShares` returns it. `token` is a capability
/// credential: the letter's key is not here (it never leaves the URL fragment), so the
/// token alone does not open the letter. It is never logged.
public struct AccountShareLink: Equatable, Sendable {
    public let noteId: String
    public let token: String
    /// The server's text, as it sent it. Nil when the column is null.
    public let expiresAt: String?
    public let createdAt: String

    public init(noteId: String, token: String, expiresAt: String?, createdAt: String) {
        self.noteId = noteId
        self.token = token
        self.expiresAt = expiresAt
        self.createdAt = createdAt
    }
}

/// What the account export reads from the server.
public struct AccountExportDetails: Equatable, Sendable {
    public let profile: AccountProfile
    /// Every tag the account has on the server.
    public let tags: [LibraryTag]
    public let shareLinks: [AccountShareLink]

    public init(profile: AccountProfile, tags: [LibraryTag], shareLinks: [AccountShareLink]) {
        self.profile = profile
        self.tags = tags
        self.shareLinks = shareLinks
    }
}

/// Why the account export could not read the server.
public enum AccountExportFailure: Error, Equatable, Sendable {
    /// No connection.
    case offline
    /// The server refused or failed, or answered with something this build does not read,
    /// or a row named another user.
    case server
    /// The stored session is another account's, or none. Nothing is shown: the session
    /// is changing.
    case accountChanged
}

/// Reads the account export's server part, for one user. Only `GET` requests.
public protocol AccountExportReader: Sendable {
    func details(for userId: LowercaseUUID) async throws -> AccountExportDetails
}

/// Writes the account export.
public enum AccountExportWriter {
    /// Each file stays inside what the web's import screen reads: 1,000 notes and 10 MiB
    /// (`MAX_IMPORT_NOTES`, `MAX_IMPORT_FILE_SIZE`). The web writes one file however
    /// large; its own import refuses one over the limit (#175). The phone splits, as its
    /// JSON export and backup do, and every part carries the profile, every tag and every
    /// share link.
    public static let limits = LibraryExporter.Limits.web

    /// Builds the files in memory. Checks `isCancelled` between notes and throws
    /// `CancellationError` when it is true.
    public static func write(
        _ notes: [LibraryNote],
        account: AccountExportDetails,
        exportedAt: Date,
        timeZone: TimeZone = .current,
        limits: LibraryExporter.Limits = limits,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> LibraryExport {
        let payloads = try AccountBackupWriter.payloads(
            notes, exportedAt: exportedAt, account: account, maxNotes: limits.maxNotes,
            maxPayloadBytes: limits.maxBytes, isCancelled: isCancelled
        )
        let baseName = fileBaseName(exportedAt, timeZone: timeZone)
        var files: [ExportFile] = []
        for (index, part) in payloads.parts.enumerated() {
            if isCancelled() { throw CancellationError() }
            let name = payloads.parts.count == 1
                ? "\(baseName).json"
                : "\(baseName)-part-\(index + 1)-of-\(payloads.parts.count).json"
            files.append(ExportFile(name: name, data: part.data, noteCount: part.noteCount, isOverSizeLimit: payloads.oversized.contains(index)))
        }
        return LibraryExport(files: files, noteCount: payloads.noteCount, lockedCount: payloads.lockedCount, oversizedCount: payloads.oversized.count)
    }

    /// `yidhan-full-backup-YYYY-MM-DD-HHMMSS`, the web's name, in local time as the
    /// phone's other exports are (`LibraryExporter.fileBaseName`).
    static func fileBaseName(_ date: Date, timeZone: TimeZone) -> String {
        LibraryExporter.fileBaseName(date, timeZone: timeZone, prefix: "yidhan-full-backup")
    }

    /// `"profile"`'s value, at the second level of `JSON.stringify(data, null, 2)`. Nil
    /// writes the empty profile a backup carries.
    static func profileSection(_ profile: AccountProfile?) -> [UInt8] {
        var out = Array("{\n    \"displayName\": ".utf8)
        if let name = profile?.displayName {
            WebJSON.appendString(name, to: &out)
        } else {
            out += Array("null".utf8)
        }
        out += Array(",\n    \"email\": ".utf8)
        WebJSON.appendString(profile?.email ?? "", to: &out)
        out += Array("\n  }".utf8)
        return out
    }

    /// Every account tag, then any tag an exported note carries that the server list
    /// lacks, once each by id, sorted as the web's tag list is.
    static func tags(_ account: [LibraryTag], _ notes: [LibraryNote]) -> [LibraryTag] {
        var seen: Set<String> = []
        var all: [LibraryTag] = []
        for tag in account where seen.insert(tag.id).inserted { all.append(tag) }
        for note in notes {
            for tag in note.tags where seen.insert(tag.id).inserted { all.append(tag) }
        }
        return LibraryExporter.sorted(all)
    }

    /// `"shareLinks"`'s value. `notes` is the whole library, locked notes included: the
    /// web looks each title up in the list it was given, and a locked note's empty title
    /// becomes "Untitled".
    static func shareLinksSection(_ links: [AccountShareLink], notes: [LibraryNote]) -> [UInt8] {
        guard !links.isEmpty else { return Array("[]".utf8) }
        var titles: [String: String] = [:]
        for note in notes where titles[note.id.value] == nil { titles[note.id.value] = note.title }
        var out = Array("[\n".utf8)
        for (index, link) in links.enumerated() {
            if index > 0 { out += Array(",\n".utf8) }
            let title = titles[link.noteId].flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
            out += Array("    {\n      \"noteTitle\": ".utf8)
            WebJSON.appendString(title, to: &out)
            out += Array(",\n      \"noteId\": ".utf8)
            WebJSON.appendString(link.noteId, to: &out)
            out += Array(",\n      \"token\": ".utf8)
            WebJSON.appendString(link.token, to: &out)
            out += Array(",\n      \"expiresAt\": ".utf8)
            if let expires = link.expiresAt { WebJSON.appendString(expires, to: &out) } else { out += Array("null".utf8) }
            out += Array(",\n      \"createdAt\": ".utf8)
            WebJSON.appendString(link.createdAt, to: &out)
            out += Array("\n    }".utf8)
        }
        out += Array("\n  ]".utf8)
        return out
    }
}

/// The words of the account export. The web calls it "Full backup".
public enum AccountExportCopy {
    public static let action = "Full backup (JSON)"
    /// Under the export rows, after "Exported files are not encrypted."
    public static let hint = "The full backup also holds your email and your letters\u{2019} links, and needs a connection."
    public static let preparing = "Preparing your full backup"
    public static let offline = "The full backup needs a connection: it reads your email and your letters from the server. Connect, then try again. Export (JSON) works without one."
    public static let failed = "The full backup could not be made. Try again in a moment."
    public static let tryAgain = "Try again"
    /// The summary of a backup with no notes: the web writes it, with the account's
    /// email, tags and letters and an empty note list.
    public static let noNotes = "No notes, in 1 file. It holds your email and tags."
    public static let split = "The web imports up to 1,000 notes or 10 MB per file, so the backup is split. Each file carries your email, tags and letters."

    public static func failure(_ failure: AccountExportFailure) -> String {
        failure == .offline ? offline : failed
    }

    /// "It lists 3 letters."
    public static func letters(_ count: Int) -> String {
        count == 1 ? "It lists 1 letter." : "It lists \(count.formatted()) letters."
    }

    /// Every sentence the summary shows, in order.
    public static func lines(_ export: LibraryExport, letters count: Int) -> [String] {
        guard !export.isEmpty else {
            return [ExportCopy.nothingToExport] + (export.lockedCount > 0 ? [ExportCopy.omitted(export.lockedCount)] : [])
        }
        var lines = [export.noteCount == 0 ? noNotes : ExportCopy.summary(export)]
        if count > 0 { lines.append(letters(count)) }
        if export.files.count > 1 { lines.append(split) }
        if export.lockedCount > 0 { lines.append(ExportCopy.omitted(export.lockedCount)) }
        if export.oversizedCount > 0 { lines.append(ExportCopy.oversized(export.oversizedCount)) }
        lines.append(ExportCopy.notEncrypted)
        return lines
    }
}

/// Runs one account export of the library that is open: the server read, then the files,
/// in memory. Holds the files until they are shared or dropped.
///
/// Like `ExportController`: it stops, and its files are dropped, as soon as the library
/// leaves `.loaded` (lock, auto-lock, sign-out, a new sign-in, a read that failed
/// closed). The server read is cancelled with it. A result that arrives after the library
/// changed is thrown away. Nothing is written to disk.
@MainActor
@Observable
public final class AccountExportController {
    public enum State: Equatable, Sendable {
        case idle
        case preparing
        /// The files, and how many letters they list.
        case ready(LibraryExport, letters: Int)
        /// Nothing was exported, and nothing is held.
        case failed(AccountExportFailure)
    }

    public private(set) var state: State = .idle

    typealias Read = @Sendable (_ userId: LowercaseUUID) async throws -> AccountExportDetails
    typealias Build = @Sendable (_ notes: [LibraryNote], _ account: AccountExportDetails, _ exportedAt: Date, _ isCancelled: () -> Bool) throws -> LibraryExport

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let userId: LowercaseUUID
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let read: Read
    @ObservationIgnored private let build: Build
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastTask: Task<Void, Never>?
    @ObservationIgnored private var run = 0

    public convenience init(
        library: Library,
        userId: LowercaseUUID,
        reader: any AccountExportReader,
        now: @escaping @MainActor () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) {
        self.init(library: library, userId: userId, now: now, read: { try await reader.details(for: $0) }) { notes, account, exportedAt, isCancelled in
            try AccountExportWriter.write(notes, account: account, exportedAt: exportedAt, timeZone: timeZone, isCancelled: isCancelled)
        }
    }

    init(library: Library, userId: LowercaseUUID, now: @escaping @MainActor () -> Date, read: @escaping Read, build: @escaping Build) {
        self.library = library
        self.userId = userId
        self.now = now
        self.read = read
        self.build = build
        watchLibrary()
    }

    public var files: [ExportFile] {
        if case .ready(let export, _) = state { return export.files }
        return []
    }

    /// Reads the server, then builds the files. Does nothing unless the library is
    /// loaded.
    public func prepare() {
        stop()
        guard case .loaded(let notes, _) = library.state else { return }
        run += 1
        let started = run
        // A clear (lock, sign-out) drops the result; a sync refresh does not. The export
        // holds the notes as they were when it was asked for, as the web's does.
        let clears = library.clears
        let exportedAt = now()
        let (read, build, userId) = (self.read, self.build, self.userId)
        state = .preparing
        task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) { () -> Result<(LibraryExport, Int), Error> in
                do {
                    let account = try await read(userId)
                    try Task.checkCancellation()
                    let export = try build(notes, account, exportedAt) { Task.isCancelled }
                    return .success((export, account.shareLinks.count))
                } catch {
                    return .failure(error)
                }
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
            case .success(let (export, letters)): self.state = .ready(export, letters: letters)
            case .failure(is CancellationError), .failure(AccountExportFailure.accountChanged): self.state = .idle
            case .failure(AccountExportFailure.offline): self.state = .failed(.offline)
            case .failure: self.state = .failed(.server)
            }
            self.task = nil
        }
        lastTask = task
    }

    /// Drops the export: a running one stops, finished files are let go, a failure is
    /// cleared.
    public func stop() {
        run += 1
        task?.cancel()
        task = nil
        state = .idle
    }

    /// Waits until the last run's work has ended. For tests.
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
