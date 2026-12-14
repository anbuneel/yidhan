import Foundation
import YidhanCore

/// One read a pull could not finish.
public struct PullError: Equatable, Sendable {
    public enum Entity: String, Sendable {
        case notes
        case tags
        case noteTags
    }

    public enum Operation: String, Sendable {
        /// The rows themselves.
        case data
        /// An id scan, which decides deletions.
        case membership
    }

    public let entity: Entity
    public let operation: Operation
    public let failure: SyncFailure
}

/// What one pull did (`PullResult` in `syncEngine.ts`), plus what iOS adds.
public struct PullResult: Equatable, Sendable {
    public var pulledNotes = 0
    public var pulledTags = 0
    public var deletedNotes = 0
    public var deletedTags = 0
    /// Links the reconcile added or removed. The web adds both to `pulledTags`.
    public var linksAdded = 0
    public var linksRemoved = 0
    /// The notes read was a full pull: no cursor, or a synced note with no confirmed hash.
    public var fullNotePull = false
    public var errors: [PullError] = []
    /// A stop (lock, auto-lock, sign-out) ended the pull before it applied anything.
    public var stopped = false

    public init() {}
}

/// Why a pull refused to apply anything at all.
public enum PullRefusal: Error, Equatable, Sendable {
    /// The server sent a note with plaintext in it, or without its encryption fields.
    /// A data incident: the whole pull fails closed.
    case plaintextServerNote(id: String)
    /// The server sent a row for another user.
    case anotherUsersRow(id: String)
}

/// Pulls server rows into the local store (milestone 168, session 3). A port of
/// `doPullRemoteChanges` in `src/services/syncEngine.ts` and `reconcileNoteTags` in
/// `src/services/noteTagSync.ts`.
///
/// A pull reads, in the web's order: the notes (from the cursor, or all of them), every
/// note id, the tags (from their cursor, falling back to all on `42703`), every tag id,
/// and every note-tag link. Each read is paged until a short page. Then it checks every
/// row and applies the lot in one store transaction.
///
/// Rules:
/// - Notes and tags are independent: a failed notes read still applies the tags.
/// - A read with a failed page applies none of its rows. iOS differs from the web,
///   which applies the pages it got: those rows could move the cursor past rows on the
///   pages it did not get.
/// - Deletions run only when all three scans read every page.
/// - A plaintext note anywhere in what was read, the trash included, fails the whole
///   pull: nothing is applied or deleted. A row in an encryption format this build
///   cannot open is stored as it is and shows as a locked note later.
/// - The pull needs no key and decrypts nothing. It never queues a write.
/// - A stop before the transaction applies nothing. Another account's session, a
///   refused session or a write refusal throws and applies nothing.
///
/// Nothing in the app builds this yet. 168-5 builds it with the transport and the drain,
/// in a `SyncEngine`, next to where the app opens the store and holds the vault key.
public final class SyncPuller: @unchecked Sendable {
    public let store: LocalNoteDatabase
    private let server: any NotePullServer
    private let testAccount: TestAccountSetting
    private let pageSize: Int
    private let now: @Sendable () -> Date

    /// The web's `PAGE_SIZE`.
    public static let defaultPageSize = 1000

    /// Tests use this to change the store after the reads and before the transaction.
    var beforeApplying: (() throws -> Void)?

    /// Refused unless `EditingPermission` allows the store's user and the server reads as
    /// that same user.
    public init(
        store: LocalNoteDatabase,
        server: any NotePullServer,
        testAccount: TestAccountSetting,
        pageSize: Int = SyncPuller.defaultPageSize,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        guard EditingPermission.allowsEditing(userId: store.userId, testAccount: testAccount) else {
            throw LocalNoteDatabase.Failure.editingNotAllowed
        }
        guard server.userId == store.userId else { throw LocalNoteDatabase.Failure.transportForAnotherUser }
        self.store = store
        self.server = server
        self.testAccount = testAccount
        self.pageSize = max(1, pageSize)
        self.now = now
    }

    /// One pull. `stopped` is read between pages and before the transaction.
    public func pull(stopped: @escaping @Sendable () -> Bool = { false }) async throws -> PullResult {
        guard EditingPermission.allowsEditing(userId: store.userId, testAccount: testAccount),
              server.userId == store.userId
        else { throw LocalNoteDatabase.Failure.editingNotAllowed }
        try store.checkWritable(store.userId)

        let shouldStop: @Sendable () -> Bool = { stopped() || Task.isCancelled }
        let cursors = try store.pullCursors()
        var result = PullResult()
        result.fullNotePull = cursors.notes == 0

        do {
            let notesAfter = cursors.notes > 0 ? ServerTimestamp.isoString(milliseconds: cursors.notes) : nil
            let notes = try await fetchAll(shouldStop) { [server] (last: ServerNoteRow?, limit) in
                try await server.notesPage(updatedAfter: notesAfter, after: try Self.pageKey(last?.id, last?.updatedAt, last != nil), limit: limit)
            }
            let noteIds = try await fetchAll(shouldStop) { [server] (last: String?, limit) in
                try await server.noteIdsPage(afterId: last, limit: limit)
            }
            let tagsAfter = cursors.tags > 0 ? ServerTimestamp.isoString(milliseconds: cursors.tags) : nil
            var tags = try await fetchAll(shouldStop) { [server] (last: ServerTagVersion?, limit) in
                try await server.tagsPage(updatedAfter: tagsAfter, after: try Self.pageKey(last?.id, last?.updatedAt, last != nil), limit: limit)
            }
            // The web's fallback: no `updated_at` column on tags yet, so read them all,
            // paged by id.
            if case .failed(let failure, _) = tags, failure.code == "42703" {
                tags = try await fetchAll(shouldStop) { [server] (last: ServerTagVersion?, limit) in
                    try await server.tagsPageById(afterId: last?.id, limit: limit)
                }
            }
            let tagIds = try await fetchAll(shouldStop) { [server] (last: String?, limit) in
                try await server.tagIdsPage(afterId: last, limit: limit)
            }
            let links = try await fetchAll(shouldStop) { [server] (last: ServerNoteTagRow?, limit) in
                try await server.noteTagsPage(after: last, limit: limit)
            }

            // Fail closed on any plaintext or foreign row in anything read, a partial
            // read included.
            for row in notes.rows {
                guard row.isLaunchEncrypted else { throw PullRefusal.plaintextServerNote(id: row.id) }
                if let owner = row.userId, owner.lowercased() != store.userId.value {
                    throw PullRefusal.anotherUsersRow(id: row.id)
                }
            }

            var batch = PullBatch()
            switch notes {
            case .complete(let rows):
                do {
                    let checked = try rows.map(Self.checkedNote)
                    batch.notes = checked
                } catch let failure as SyncFailure {
                    result.errors.append(PullError(entity: .notes, operation: .data, failure: failure))
                }
            case .failed(let failure, _):
                result.errors.append(PullError(entity: .notes, operation: .data, failure: failure))
            }
            batch.noteIds = membership(noteIds, entity: .notes, into: &result)
            switch tags {
            case .complete(let rows):
                do {
                    let checked = try rows.map(Self.checkedTag)
                    batch.tags = checked
                } catch let failure as SyncFailure {
                    result.errors.append(PullError(entity: .tags, operation: .data, failure: failure))
                }
            case .failed(let failure, _):
                result.errors.append(PullError(entity: .tags, operation: .data, failure: failure))
            }
            batch.tagIds = membership(tagIds, entity: .tags, into: &result)
            switch links {
            case .complete(let rows):
                let checked = rows.compactMap { row -> PulledLink? in
                    guard LocalNoteDatabase.isLowercaseUUID(row.noteId), LocalNoteDatabase.isLowercaseUUID(row.tagId) else { return nil }
                    return PulledLink(noteId: row.noteId, tagId: row.tagId)
                }
                if checked.count == rows.count {
                    batch.links = Set(checked)
                } else {
                    result.errors.append(PullError(entity: .noteTags, operation: .membership, failure: .refused("Malformed note_tags row")))
                }
            case .failed(let failure, _):
                result.errors.append(PullError(entity: .noteTags, operation: .membership, failure: failure))
            }

            if shouldStop() { throw Stopped() }
            try store.checkWritable(store.userId)
            try beforeApplying?()
            if shouldStop() { throw Stopped() }
            let applied = try store.applyPull(batch, at: now())
            result.pulledNotes = applied.pulledNotes
            result.deletedNotes = applied.deletedNotes
            result.pulledTags = applied.pulledTags
            result.deletedTags = applied.deletedTags
            result.linksAdded = applied.linksAdded
            result.linksRemoved = applied.linksRemoved
            return result
        } catch is Stopped {
            var stoppedResult = PullResult()
            stoppedResult.fullNotePull = result.fullNotePull
            stoppedResult.stopped = true
            return stoppedResult
        }
    }

    // MARK: Reading

    private struct Stopped: Error {}

    private enum Fetch<Row> {
        case complete([Row])
        case failed(SyncFailure, partial: [Row])

        var rows: [Row] {
            switch self {
            case .complete(let rows), .failed(_, let rows): return rows
            }
        }
    }

    /// Reads keyset pages, each after the last row of the one before, until a short page. A failed page ends the read as failed. A stop,
    /// or a failure that is a cancellation (another account, a refused session, a write
    /// refusal), ends the whole pull.
    private func fetchAll<Row>(
        _ shouldStop: @Sendable () -> Bool,
        _ page: (Row?, Int) async throws -> [Row]
    ) async throws -> Fetch<Row> {
        var rows: [Row] = []
        while true {
            if shouldStop() { throw Stopped() }
            do {
                let next = try await page(rows.last, pageSize)
                rows += next
                if next.count < pageSize { return .complete(rows) }
            } catch let failure as SyncFailure {
                if shouldStop() { throw Stopped() }
                if failure.isCancellation { throw failure }
                return .failed(failure, partial: rows)
            } catch is CancellationError {
                throw Stopped()
            } catch {
                return .failed(.refused("Pull read failed: \(error)"), partial: rows)
            }
        }
    }

    /// The key for the page after `id`. A row with no `updated_at` cannot key a page, so
    /// the read fails rather than loop or skip.
    private static func pageKey(_ id: String?, _ updatedAt: String?, _ hasLast: Bool) throws -> PullPageKey? {
        guard hasLast else { return nil }
        guard let id, let updatedAt, !updatedAt.isEmpty else { throw SyncFailure.refused("A pulled row has no updated_at") }
        return PullPageKey(updatedAt: updatedAt, id: id)
    }

    private func membership(_ fetch: Fetch<String>, entity: PullError.Entity, into result: inout PullResult) -> Set<String>? {
        switch fetch {
        case .complete(let ids):
            guard ids.allSatisfy(LocalNoteDatabase.isLowercaseUUID) else {
                result.errors.append(PullError(entity: entity, operation: .membership, failure: .refused("Malformed id in \(entity.rawValue) scan")))
                return nil
            }
            return Set(ids)
        case .failed(let failure, _):
            result.errors.append(PullError(entity: entity, operation: .membership, failure: failure))
            return nil
        }
    }

    // MARK: Checking rows

    /// An encrypted server note with every field the store needs. The caller has
    /// checked it is encrypted. A row missing a timestamp fails the notes read.
    static func checkedNote(_ row: ServerNoteRow) throws -> PulledNote {
        guard LocalNoteDatabase.isLowercaseUUID(row.id),
              let updatedAt = row.updatedAt, let stamp = ServerStamp(updatedAt),
              let createdText = row.createdAt, let createdAt = ServerTimestamp.milliseconds(createdText),
              let displayAt = ServerTimestamp.milliseconds(row.displayUpdatedAt ?? updatedAt),
              let payload = row.encryptedPayload, let iv = row.encryptionIv,
              let version = row.encryptionVersion, let hash = row.contentHash
        else { throw SyncFailure.refused("Malformed server note \(row.id)") }
        var deletedAt: Int64?
        if let text = row.deletedAt {
            guard let ms = ServerTimestamp.milliseconds(text) else { throw SyncFailure.refused("Malformed server note \(row.id)") }
            deletedAt = ms
        }
        return PulledNote(
            id: row.id, pinned: row.pinned ?? false, deletedAt: deletedAt, createdAt: createdAt,
            displayUpdatedAt: displayAt, stamp: stamp,
            encryptedPayload: payload, encryptionIv: iv, encryptionVersion: version, contentHash: hash
        )
    }

    /// A server tag the store can hold. A colour outside `TAG_COLORS` is stored as
    /// `stone`, the server's default, as the tag repair does (168-2).
    static func checkedTag(_ row: ServerTagVersion) throws -> PulledTag {
        guard LocalNoteDatabase.isLowercaseUUID(row.id), let name = row.name, !name.isEmpty,
              let createdText = row.createdAt, let createdAt = ServerTimestamp.milliseconds(createdText),
              let serverTime = ServerTimestamp.milliseconds(row.serverTime ?? createdText)
        else { throw SyncFailure.refused("Malformed server tag \(row.id)") }
        let color = row.color.flatMap { TagColor.keys.contains($0) ? $0 : nil } ?? "stone"
        return PulledTag(id: row.id, name: name, color: color, createdAt: createdAt, serverTime: serverTime)
    }
}
