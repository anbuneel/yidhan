import Foundation
import YidhanCore

/// The kept drafts of one user (issue 353): words a lock-time or background save could
/// not store, sealed under the vault key, one small file per note.
///
/// They live beside the database, not inside it, because the database may be what
/// failed: `<directory>/<userId>/drafts/<slot>.draft`. The folder has the database's
/// backup exclusion and file protection. Each write is atomic. Only the sealed form is
/// written (`KeptDraftCipher`): no title, body or other plain text reaches the disk, a
/// log or an error, and the file name is the note id.
///
/// A slot is the note id, or `<noteId>.<n>` for a second draft of the same note. A write
/// replaces only the slot it is given: the one whose words the screen holds. A draft the
/// reader has not restored or discarded is never replaced by different words; those go
/// to a free slot beside it.
///
/// Sign-out deletes them with the rest of the local data (`deleteAllLocalData` removes
/// the whole folder). A refused session and a launch with nobody signed in keep them, as
/// they keep the database.
///
/// When a draft itself cannot be written, the loss is recorded (`recordLoss`), so the
/// next unlock says that words from the last session could not be kept. It is recorded
/// in memory, and in a marker file when the disk allows one. The marker holds no text.
@MainActor
public final class KeptDrafts {
    public enum Failure: Error, Equatable, Sendable {
        /// `EditingPermission` does not allow this user to write.
        case notAllowed
        /// The key is another user's.
        case wrongUser
        case cannotSeal
        case cannotWrite
    }

    /// One file found in the folder.
    public enum Entry: Equatable, Sendable {
        case readable(KeptDraft, slot: String)
        /// The file is there but does not open with this key: another key, a corrupt or
        /// empty file. Never deleted silently.
        case unreadable(noteId: LowercaseUUID, slot: String)

        public var noteId: LowercaseUUID {
            switch self {
            case .readable(let draft, _): draft.noteId
            case .unreadable(let noteId, _): noteId
            }
        }

        public var slot: String {
            switch self {
            case .readable(_, let slot), .unreadable(_, let slot): slot
            }
        }

        public var draft: KeptDraft? {
            if case .readable(let draft, _) = self { return draft }
            return nil
        }
    }

    public let userId: LowercaseUUID
    /// `<directory>/<userId>/drafts`.
    public let folder: URL
    private let lossMarker: URL
    private let mayWrite: Bool

    /// Tests use this to fail a write before it reaches the disk.
    var beforeWrite: ((URL) throws -> Void)?
    /// Tests use this to fail the loss marker too.
    var beforeMarkingLoss: (() throws -> Void)?

    /// Losses recorded this run, by user folder, for when the marker file could not be
    /// written either.
    private static var lossesInMemory: Set<String> = []

    init(userDirectory: URL, userId: LowercaseUUID, mayWrite: Bool) {
        self.userId = userId
        folder = userDirectory.appendingPathComponent("drafts", isDirectory: true)
        lossMarker = userDirectory.appendingPathComponent("kept-drafts-lost", isDirectory: false)
        self.mayWrite = mayWrite
    }

    /// The kept drafts beside a user's database.
    public convenience init(for store: LocalNoteDatabase) {
        self.init(
            userDirectory: store.databaseURL.deletingLastPathComponent(),
            userId: store.userId,
            mayWrite: EditingPermission.allowsEditing(userId: store.userId, testAccount: store.testAccount)
        )
    }

    private func url(slot: String) -> URL {
        folder.appendingPathComponent("\(slot).draft", isDirectory: false)
    }

    /// The note a slot belongs to: `<noteId>` or `<noteId>.<n>` with n of 2 or more.
    static func noteId(ofSlot slot: String) -> LowercaseUUID? {
        let parts = slot.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return nil }
        let stem = String(parts[0])
        guard let noteId = LowercaseUUID(stem), noteId.value == stem else { return nil }
        if parts.count == 2 {
            guard let n = Int(parts[1]), n >= 2, String(n) == parts[1] else { return nil }
        }
        return noteId
    }

    /// The first slot of a note with no file in it.
    private func freeSlot(for noteId: LowercaseUUID) -> String {
        if !FileManager.default.fileExists(atPath: url(slot: noteId.value).path) { return noteId.value }
        var n = 2
        while FileManager.default.fileExists(atPath: url(slot: "\(noteId.value).\(n)").path) { n += 1 }
        return "\(noteId.value).\(n)"
    }

    // MARK: Writing

    /// Seals and writes a draft. With `slot`, it replaces that file: pass only the slot
    /// whose words the screen holds. Without, it takes a free slot and never touches
    /// another draft. Atomic: a crash leaves the old file or the new one, never half of
    /// either. Returns the slot written.
    @discardableResult
    public func write(_ draft: KeptDraft, keys: HeldKeys, replacing slot: String? = nil) throws(Failure) -> String {
        guard mayWrite else { throw .notAllowed }
        guard keys.userId == userId else { throw .wrongUser }
        let sealed: SealedKeptDraft
        do { sealed = try KeptDraftCipher.seal(draft, userId: userId, keys: keys.keys) } catch { throw .cannotSeal }
        let object: [String: Any] = ["format": SealedKeptDraft.format, "iv": sealed.iv, "ciphertext": sealed.ciphertext]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { throw .cannotSeal }
        if let slot, Self.noteId(ofSlot: slot) != draft.noteId { throw .cannotWrite }
        let written = slot ?? freeSlot(for: draft.noteId)
        let target = url(slot: written)
        do {
            try StoreFiles.prepareDirectory(folder)
            try beforeWrite?(target)
            #if os(iOS)
            try data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: target, options: [.atomic])
            #endif
        } catch {
            throw .cannotWrite
        }
        // The folder is already excluded from backup and protected; this is the file's own.
        try? StoreFiles.protect(target)
        return written
    }

    /// Deletes one draft file. Nothing else.
    public func delete(slot: String) {
        guard Self.noteId(ofSlot: slot) != nil else { return }
        try? FileManager.default.removeItem(at: url(slot: slot))
    }

    // MARK: Reading

    /// Every draft in the folder, newest first, then unreadable ones. A file that does
    /// not open is listed as unreadable; nothing here throws or deletes.
    public func entries(keys: MasterKey) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var readable: [(KeptDraft, String)] = []
        var unreadable: [(LowercaseUUID, String)] = []
        for name in names where name.hasSuffix(".draft") {
            let slot = String(name.dropLast(".draft".count))
            guard let noteId = Self.noteId(ofSlot: slot) else { continue }
            if let draft = open(slot, noteId: noteId, keys: keys) {
                readable.append((draft, slot))
            } else {
                unreadable.append((noteId, slot))
            }
        }
        readable.sort { ($0.0.keptAt, $0.1) > ($1.0.keptAt, $1.1) }
        unreadable.sort { $0.1 < $1.1 }
        return readable.map { Entry.readable($0.0, slot: $0.1) } + unreadable.map { Entry.unreadable(noteId: $0.0, slot: $0.1) }
    }

    private func open(_ slot: String, noteId: LowercaseUUID, keys: MasterKey) -> KeptDraft? {
        guard let data = try? Data(contentsOf: url(slot: slot)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["format"] as? Int == SealedKeptDraft.format,
              let iv = object["iv"] as? String,
              let ciphertext = object["ciphertext"] as? String
        else { return nil }
        return try? KeptDraftCipher.open(SealedKeptDraft(iv: iv, ciphertext: ciphertext), noteId: noteId, userId: userId, keys: keys)
    }

    // MARK: Lost words

    /// A draft could not be kept. Never throws: the lock goes on whatever happens here.
    public func recordLoss() {
        guard mayWrite else { return }
        Self.lossesInMemory.insert(lossMarker.deletingLastPathComponent().path)
        do {
            try beforeMarkingLoss?()
            try Data().write(to: lossMarker, options: [.atomic])
            try? StoreFiles.protect(lossMarker)
        } catch {
            // Kept in memory above, for this run.
        }
    }

    /// Whether words from an earlier session could not be kept.
    public var wordsWereLost: Bool {
        Self.lossesInMemory.contains(lossMarker.deletingLastPathComponent().path)
            || FileManager.default.fileExists(atPath: lossMarker.path)
    }

    /// The reader saw the notice.
    public func clearLoss() {
        Self.lossesInMemory.remove(lossMarker.deletingLastPathComponent().path)
        try? FileManager.default.removeItem(at: lossMarker)
    }

    /// Sign-out: forgets the in-memory losses of every user under `root` (the files go
    /// with the folder).
    public static func forgetLosses(under root: URL?) {
        guard let root else {
            lossesInMemory = []
            return
        }
        let prefix = root.standardizedFileURL.path
        lossesInMemory = lossesInMemory.filter { !URL(fileURLWithPath: $0).standardizedFileURL.path.hasPrefix(prefix) }
    }
}
