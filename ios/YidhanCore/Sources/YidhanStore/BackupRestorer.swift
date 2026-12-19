import Foundation
import Observation
import YidhanCore

/// The words of the restore. The size refusal is `useImport.ts`'s; the rest are new.
public enum RestoreCopy {
    public static let title = "Restore a backup"
    public static let openTitle = "Open this backup"
    public static let openBody = "Enter the passphrase you chose when this backup was made. It is not your account passphrase."
    public static let passphraseLabel = "Backup passphrase"
    public static let open = "Open backup"
    public static let opening = "Opening\u{2026}"
    public static let restore = "Restore"
    public static let restoring = "Restoring\u{2026}"
    public static let cancel = "Cancel"
    public static let done = "Done"
    public static let enterPassphrase = "Enter the passphrase you chose for this backup."
    public static let tooLarge = "File too large. Maximum size is 10MB."
    public static let unreadable = "That file could not be read."
    public static let nothingInIt = "This backup holds no notes. Nothing was restored."
    public static let notSaved = "The backup could not be restored. Nothing was changed."

    /// The web's words for a refused payload (`useImport.ts`), and that nothing was
    /// written.
    public static func refused(_ refusal: BackupRestorePlan.Refusal) -> String {
        "Nothing was restored. Import failed: \(refusal.message)"
    }

    /// "12 notes and 3 tags."
    public static func contents(_ summary: BackupRestorer.Summary) -> String {
        let notes = summary.noteCount == 1 ? "1 note" : "\(summary.noteCount.formatted()) notes"
        guard summary.tagCount > 0 else { return "\(notes)." }
        let tags = summary.tagCount == 1 ? "1 tag" : "\(summary.tagCount.formatted()) tags"
        return "\(notes) and \(tags)."
    }

    public static func newTags(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return count == 1 ? "1 tag is new to this account." : "\(count.formatted()) tags are new to this account."
    }

    /// "Made 19 Dec 2026 at 08:15."
    public static func made(_ date: Date) -> String {
        "Made \(date.formatted(date: .abbreviated, time: .shortened))."
    }

    public static let addedNotReplaced = "Restored notes are added beside the notes you have, as new notes. Nothing here is replaced or merged, so a note restored twice appears twice."

    public static func restored(_ count: Int) -> String {
        count == 1 ? "Restored 1 note." : "Restored \(count.formatted()) notes."
    }

    public static let syncsLater = "They sync when this device is online."
}

/// One restore of a `.yidhan` backup into the open account (173-1): a file, its backup
/// passphrase, a review of what it holds, then the write.
///
/// It exists only beside an open `NoteSyncSession`, which only the test account has, as
/// every control that writes. The rules:
/// - The file is checked before the passphrase is asked for: over 10 MiB, or not a
///   backup, or damaged, it is refused with the reason. Nothing is derived.
/// - A wrong passphrase asks again. Every other failure ends the restore with the reason.
/// - What will be restored is shown first. Nothing is written until the reader confirms.
/// - The write is one transaction (`restoreBackup`): all of it or none of it.
/// - A lock, auto-lock or sign-out at any step ends the restore, drops the file, the
///   payload and the plan from memory, and writes nothing. A result that arrives after
///   that is thrown away. A restore never writes for any account but the one it began
///   in, and never with a wiped key.
/// - The passphrase is passed to the work and never kept.
@MainActor
@Observable
public final class BackupRestorer {
    public struct Summary: Equatable, Sendable {
        public let fileName: String
        public let noteCount: Int
        public let tagCount: Int
        public let newTagCount: Int
        /// When the backup says it was made, as written. Nil if it does not say.
        public let createdAt: Date?
    }

    public enum State: Equatable, Sendable {
        case idle
        /// A file that is a backup, waiting for its passphrase. `error` is the last try's.
        case needsPassphrase(fileName: String, error: String?)
        case opening(fileName: String)
        case review(Summary)
        case restoring(Summary)
        case done(RestoreWriteResult)
        case failed(String)
    }

    public private(set) var state: State = .idle
    public let session: NoteSyncSession
    /// True while a step runs off the main thread: opening or restoring.
    public var isWorking: Bool {
        switch state {
        case .opening, .restoring: true
        default: false
        }
    }

    /// True once the key cleared: nothing is held and nothing starts.
    public private(set) var isRetired = false

    typealias Open = @Sendable (_ file: Data, _ passphrase: String, _ now: Date) throws -> BackupRestorePlan
    typealias Prepare = @Sendable (_ plan: BackupRestorePlan, _ userId: LowercaseUUID, _ keys: MasterKey) throws -> PreparedRestore

    @ObservationIgnored private let keys: () -> MasterKey?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let openFile: Open
    @ObservationIgnored private let prepare: Prepare
    @ObservationIgnored private var keyObservation: KeyClearObservation?
    @ObservationIgnored private var file: (name: String, data: Data, createdAt: Date?)?
    @ObservationIgnored private var plan: BackupRestorePlan?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var lastTask: Task<Void, Never>?
    @ObservationIgnored private var run = 0

    public convenience init(session: NoteSyncSession, keys: @escaping () -> MasterKey?, keyHolder: VaultKeyHolder? = nil, now: @escaping () -> Date = Date.init) {
        self.init(session: session, keys: keys, keyHolder: keyHolder, now: now, open: { data, passphrase, now in
            let payload = try EncryptedBackup.open(fileData: data, passphrase: passphrase)
            return try BackupRestorePlan.read(payload: payload, now: now)
        }, prepare: { plan, userId, keys in
            try PreparedRestore.prepare(plan, userId: userId, keys: keys)
        })
    }

    init(session: NoteSyncSession, keys: @escaping () -> MasterKey?, keyHolder: VaultKeyHolder?, now: @escaping () -> Date, open: @escaping Open, prepare: @escaping Prepare) {
        self.session = session
        self.keys = keys
        self.now = now
        self.openFile = open
        self.prepare = prepare
        keyObservation = keyHolder?.observeWillClear { [weak self] in
            MainActor.assumeIsolated { self?.retire() }
        }
    }

    // MARK: Steps

    /// The file the picker returned, read into memory. Checked at once: too large, not a
    /// backup or damaged ends here, before any passphrase is asked for.
    public func choose(fileName: String, data: Data) {
        guard canWrite else { return }
        cancel()
        guard data.count <= BackupRestore.maxFileByteCount else {
            state = .failed(RestoreCopy.tooLarge)
            return
        }
        // The web reads a file that is not JSON at all as a damaged backup, since its
        // importer only sends here what looks like one. The phone's picker takes any
        // file, so a photo or a PDF is called what it is.
        guard Self.startsAsJSONObject(data) else {
            state = .failed(EncryptedBackup.Failure.notABackup.message)
            return
        }
        let envelope: EncryptedBackup.Envelope
        do {
            envelope = try EncryptedBackup.readEnvelope(fileData: data)
        } catch {
            state = .failed(error.message)
            return
        }
        file = (fileName, data, envelope.createdAt.flatMap(Self.parseCreatedAt))
        state = .needsPassphrase(fileName: fileName, error: nil)
    }

    /// The picker could not hand over the file.
    public func chooseFailed() {
        cancel()
        state = .failed(RestoreCopy.unreadable)
    }

    /// Opens the chosen file with `passphrase`: Argon2id, then the importer's checks, off
    /// the main thread. A wrong passphrase asks again.
    public func open(passphrase: String) {
        guard canWrite, let file, case .needsPassphrase = state else { return }
        guard !passphrase.isEmpty else {
            state = .needsPassphrase(fileName: file.name, error: RestoreCopy.enterPassphrase)
            return
        }
        let started = begin()
        let openFile = self.openFile
        let data = file.data
        let at = now()
        state = .opening(fileName: file.name)
        task = Task { [weak self] in
            let result = await Self.detached { try openFile(data, passphrase, at) }
            guard let self, self.isCurrent(started) else { return }
            self.task = nil
            switch result {
            case .success(let plan):
                guard !plan.notes.isEmpty else {
                    self.drop()
                    self.state = .failed(RestoreCopy.nothingInIt)
                    return
                }
                // The web's import stops at a new tag whose name the account already has;
                // say so now, before the review offers a restore that cannot be written.
                let existing = ((try? self.session.store.tagList()) ?? []).map(\.name)
                let resolved: [Int?]
                do {
                    resolved = try BackupRestorePlan.resolveTags(plan.tags, existingNames: existing)
                } catch let refusal as BackupRestorePlan.Refusal {
                    self.drop()
                    self.state = .failed(RestoreCopy.refused(refusal))
                    return
                } catch {
                    self.drop()
                    self.state = .failed(RestoreCopy.notSaved)
                    return
                }
                self.plan = plan
                self.state = .review(self.summary(of: plan, file: file, newTagCount: resolved.filter { $0 == nil }.count))
            case .failure(let failure as EncryptedBackup.Failure) where failure == .wrongPassphrase:
                self.state = .needsPassphrase(fileName: file.name, error: failure.message)
            case .failure(let failure as EncryptedBackup.Failure):
                self.drop()
                self.state = .failed(failure.message)
            case .failure(let refusal as BackupRestorePlan.Refusal):
                self.drop()
                self.state = .failed(RestoreCopy.refused(refusal))
            case .failure:
                self.drop()
                self.state = .failed(RestoreCopy.notSaved)
            }
        }
        lastTask = task
    }

    /// Writes what the review showed. Encrypts off the main thread, then writes in one
    /// transaction on it, after checking again that the same account is open and its key
    /// is held.
    public func confirm() {
        guard canWrite, let plan, case .review(let summary) = state, let keys = keys(), !keys.isWiped else { return }
        let userId = session.userId
        let started = begin()
        let prepare = self.prepare
        state = .restoring(summary)
        task = Task { [weak self] in
            let result = await Self.detached { try prepare(plan, userId, keys) }
            guard let self, self.isCurrent(started) else { return }
            self.task = nil
            guard case .success(let prepared) = result else {
                self.drop()
                self.state = .failed(RestoreCopy.notSaved)
                return
            }
            // The lock or sign-out that would have stopped this has already run
            // `retire()`; these catch a session swapped without one.
            guard self.canWrite, self.session.userId == userId, prepared.userId == userId, !keys.isWiped else {
                self.drop()
                self.state = .idle
                return
            }
            do {
                let written = try self.session.applyLocalChange({ try $0.restoreBackup(prepared, at: self.now()) }, changed: { $0.notes > 0 })
                self.drop()
                self.state = .done(written)
            } catch let refusal as BackupRestorePlan.Refusal {
                // A tag made on another device since the review can still collide.
                self.drop()
                self.state = .failed(RestoreCopy.refused(refusal))
            } catch {
                self.drop()
                self.state = .failed(RestoreCopy.notSaved)
            }
        }
        lastTask = task
    }

    /// Ends the restore wherever it is: the file, payload and plan leave memory.
    public func cancel() {
        run += 1
        task?.cancel()
        task = nil
        drop()
        state = .idle
    }

    /// The key cleared (lock, auto-lock, sign-out): end everything, and start nothing
    /// again.
    public func retire() {
        keyObservation?.cancel()
        keyObservation = nil
        cancel()
        isRetired = true
    }

    /// Waits until the last step's work has ended. For tests.
    func waitForRun() async {
        await lastTask?.value
    }

    // MARK: Inside

    private var canWrite: Bool {
        !isRetired && !session.isClosed && !session.syncStopped
    }

    private func begin() -> Int {
        run += 1
        task?.cancel()
        return run
    }

    private func isCurrent(_ started: Int) -> Bool {
        run == started && !isRetired && !Task.isCancelled
    }

    private func drop() {
        file = nil
        plan = nil
    }

    private func summary(of plan: BackupRestorePlan, file: (name: String, data: Data, createdAt: Date?), newTagCount: Int) -> Summary {
        Summary(fileName: file.name, noteCount: plan.notes.count, tagCount: plan.tags.count, newTagCount: newTagCount, createdAt: file.createdAt)
    }

    private static func startsAsJSONObject(_ data: Data) -> Bool {
        let first = data.prefix(64).drop { [0x20, 0x09, 0x0A, 0x0D].contains($0) }.first
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        if data.starts(with: bom) { return startsAsJSONObject(data.dropFirst(3)) }
        return first == UInt8(ascii: "{")
    }

    private static func parseCreatedAt(_ text: String) -> Date? {
        JSDateParser.parse(text).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    /// Runs `work` off the main actor. Cancelling the caller cancels it; its result is
    /// then dropped by `isCurrent`.
    private static func detached<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        let inner = Task.detached(priority: .userInitiated) { Result { try work() } }
        return await withTaskCancellationHandler {
            await inner.value
        } onCancel: {
            inner.cancel()
        }
    }
}

private extension Error {
    var message: String {
        (self as? EncryptedBackup.Failure)?.message ?? RestoreCopy.unreadable
    }
}
