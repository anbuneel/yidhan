import Foundation
import YidhanCore

/// The real `SyncTransport` (milestone 168, session 2): sends one queue entry through a
/// `NoteWriteServer` and records what the server confirmed in the local store.
///
/// A port of `processNoteOperation`, `processTagOperation` and `processNoteTagOperation`
/// in `src/services/syncEngine.ts`, with the rules plan section 168 lists under
/// "Writes". Where iOS differs from the web, the comment says so.
///
/// Every send is safe to repeat. The drain removes an entry only after its send returns,
/// so a crash, a lock or a lost answer sends it again: a create checks first whether
/// the row exists, an update filters on the server's raw `updated_at`, a delete of a
/// row already gone is done.
///
/// "Synced" is written only from a row the server returned or a read that found it,
/// never before the reply. A conflict marks the local note and keeps the server's
/// version; it changes neither. Showing and resolving it is 168-4.
///
/// Nothing in the app builds this yet. 168-5 builds it with the drain, next to where the
/// app opens the store and holds the vault key, once editing turns on for real accounts.
public final class ServerSyncTransport: SyncTransport, @unchecked Sendable {
    public let userId: LowercaseUUID
    private let store: LocalNoteDatabase
    private let server: any NoteWriteServer
    private let testAccount: TestAccountSetting
    private let clientVersionGate: ClientVersionGate
    private let now: @Sendable () -> Date

    /// Refused unless `EditingPermission` allows the store's user, and the server writes
    /// as that same user.
    public init(
        store: LocalNoteDatabase,
        server: any NoteWriteServer,
        testAccount: TestAccountSetting,
        clientVersionGate: ClientVersionGate = ClientVersionGate(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        guard EditingPermission.allowsEditing(userId: store.userId, testAccount: testAccount) else {
            throw LocalNoteDatabase.Failure.editingNotAllowed
        }
        guard server.userId == store.userId else { throw LocalNoteDatabase.Failure.transportForAnotherUser }
        userId = store.userId
        self.store = store
        self.server = server
        self.testAccount = testAccount
        self.clientVersionGate = clientVersionGate
        self.now = now
    }

    public func send(_ entry: QueueEntryRow) async -> SyncSendOutcome {
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount),
              server.userId == userId,
              !clientVersionGate.blocksSends
        else { return .failed(.writesNotAllowed) }
        do {
            try store.checkWritable(userId)
            // iOS addition: an entry compacted away or re-pointed (a tag name clash)
            // since the drain read the queue is not sent. Its removal is recorded as
            // done, which changes nothing.
            guard try store.queueEntryIsCurrent(entry) else { return .processed }
        } catch {
            return .failed(.writesNotAllowed)
        }
        do {
            return try await route(entry)
        } catch let failure as SyncFailure {
            return .failed(failure)
        } catch is CancellationError {
            return .failed(.cancelled)
        } catch let refusal as LocalNoteDatabase.Failure {
            switch refusal {
            case .editingNotAllowed, .wrongUser, .databaseBehind, .transportForAnotherUser:
                // The store stopped taking writes mid-send. Record nothing.
                return .failed(.writesNotAllowed)
            default:
                return .failed(.refused("Local store refused: \(refusal)"))
            }
        } catch {
            // A local database error after the server answered. The send is safe to
            // repeat, so it retries.
            return .failed(.retryable("Local store write failed: \(error)"))
        }
    }

    private func route(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        switch (QueueEntityType(rawValue: entry.entityType), QueueOperation(rawValue: entry.operation)) {
        case (.note, .create): return try await createNote(entry)
        case (.note, .update): return try await updateNote(entry)
        case (.note, .softDelete): return try await softDeleteNote(entry)
        case (.note, .restore): return try await patchNoteOrRebuild(entry, ["deleted_at": .null], select: "*")
        case (.note, .pin): return try await pinNote(entry)
        case (.note, .delete): return try await deleteNote(entry)
        case (.tag, .create): return try await createTag(entry)
        case (.tag, .update): return try await updateTag(entry)
        case (.tag, .delete): return try await deleteTag(entry)
        case (.noteTag, .addTag): return try await addLink(entry)
        case (.noteTag, .removeTag): return try await removeLink(entry)
        default:
            // The web drops an unknown entry. Here it blocks, so it stays visible and
            // nothing unknown is sent.
            throw SyncFailure.refused("Unsupported queue entry \(entry.entityType)/\(entry.operation)")
        }
    }

    // MARK: Note create

    private func createNote(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let noteId = try Self.noteId(entry)
        let payload = try Self.payload(entry)
        let encrypted = try Self.encryptedFields(payload, noteId: noteId, operation: "create")
        if let pinned = payload["pinned"], !Self.isBool(pinned) { throw SyncFailure.refused("Refusing create sync: malformed pinned for \(noteId)") }

        guard let payloadHash = Self.string(encrypted["content_hash"]) else {
            throw SyncFailure.refused("Refusing create sync: no content hash for \(noteId)")
        }

        // Idempotency: a create sent before (a crash before it was marked done) left a
        // row. A failed check throws; it never falls through to an insert.
        if let existing = try await server.noteStamp(id: noteId) {
            return try await settleExistingCreate(noteId: noteId, existing: existing, payloadHash: payloadHash)
        }

        // The row is gone because another device deleted it (168-4): insert nothing
        // until the delete conflict is resolved, or the drain undoes that delete.
        try holdWhileDeletedOnAnotherDevice(noteId)

        // Insert mapping: `created_at` and `display_updated_at` from the client, never
        // `updated_at`, which the database sets to now. An old `updated_at` would put
        // the note behind every other device's pull cursor. The web sends the two only
        // from an import's payload; iOS also sends them from the local row, as the
        // plan's insert mapping says.
        var body = encrypted
        body["id"] = .string(noteId)
        body["title"] = .string("")
        body["content"] = .string("")
        body["pinned"] = .bool(Self.bool(payload["pinned"]) ?? false)
        let local = try store.note(id: LowercaseUUID(noteId)!)
        if let createdAt = payload["createdAt"] as? String {
            body["created_at"] = .string(createdAt)
        } else if let local {
            body["created_at"] = .string(ServerTimestamp.isoString(milliseconds: local.createdAt))
        }
        if let updatedAt = payload["updatedAt"] as? String {
            body["display_updated_at"] = .string(updatedAt)
        } else if let local {
            body["display_updated_at"] = .string(ServerTimestamp.isoString(milliseconds: local.updatedAt))
        }

        let created: ServerNoteRow?
        do {
            created = try await server.insertNote(body)
        } catch let failure as SyncFailure where failure.code == "23505" {
            // iOS addition: a row with this id appeared between the check and the
            // insert. Read it and settle it as the check would have. The tag repair
            // never runs for a note.
            guard let existing = try await server.noteStamp(id: noteId) else { throw failure }
            return try await settleExistingCreate(noteId: noteId, existing: existing, payloadHash: payloadHash)
        }

        // The insert can succeed while row-level security filters the returned row.
        let rawUpdatedAt: String
        if let created {
            guard let value = created.updatedAt else { throw SyncFailure.refused("Created note \(noteId) came back with no updated_at") }
            rawUpdatedAt = value
        } else if let value = try await server.noteUpdatedAt(id: noteId) {
            rawUpdatedAt = value
        } else {
            throw SyncFailure.retryable("Created note \(noteId) did not appear on the server")
        }
        try store.markNoteSynced(noteId: noteId, stamp: try Self.stamp(rawUpdatedAt), confirmedHash: .some(payloadHash))
        return .processed
    }

    /// A create found its row already on the server. The web marks it synced with
    /// whatever the row holds. iOS counts it as this create's success only when the
    /// row holds the create's own words (its content hash). A create entry's payload
    /// never changes on iOS: a later edit queues a separate update. So any other hash
    /// is another device's edit, and it is a conflict: nothing is marked seen or
    /// confirmed, and neither copy changes. The update queued after it then stops at
    /// the conflict too. A row with no hash fails closed.
    private func settleExistingCreate(noteId: String, existing: ServerNoteStamp, payloadHash: String) async throws -> SyncSendOutcome {
        guard let serverHash = existing.contentHash, !serverHash.isEmpty else {
            throw SyncFailure.refused("Server note \(noteId) has no content hash")
        }
        if serverHash == payloadHash {
            try store.markNoteSynced(noteId: noteId, stamp: try Self.stamp(existing.updatedAt), confirmedHash: .some(serverHash))
            return .processed
        }
        guard let serverNote = try await readNoteForWrite(noteId) else {
            throw SyncFailure.retryable("Note \(noteId) disappeared while its create was settled")
        }
        try store.recordNoteConflict(noteId: noteId, server: serverNote, at: now())
        return .conflict
    }

    // MARK: Note update

    private func updateNote(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let noteId = try Self.noteId(entry)
        guard let local = try store.note(id: LowercaseUUID(noteId)!) else {
            return .processed // Deleted here: nothing left to send.
        }
        try Self.checkLocalRow(local)
        let payload = try Self.payload(entry)
        let encrypted = try Self.encryptedFields(payload, noteId: noteId, operation: "update")
        let payloadHash = Self.string(encrypted["content_hash"])

        // A failed read throws. It never falls through to an unconditional write.
        let serverNote = try await readNoteForWrite(noteId)

        // A note in conflict is never written until 168-4 resolves it. The conflict
        // check below would not catch this when the note was never confirmed
        // (`lastSyncedAt` nil): a retried create that found another device's edit.
        if local.syncStatus == "conflict" {
            if let serverNote { try store.recordNoteConflict(noteId: noteId, server: serverNote, at: now()) }
            return .conflict
        }

        if let serverNote, local.lastSyncedAt != nil {
            let serverRaw = serverNote.updatedAt ?? ""
            if try serverMovedSinceLastSync(serverRaw: serverRaw, local: local) {
                if serverNote.contentHash == local.contentHash
                    || (local.confirmedContentHash != nil && serverNote.contentHash == local.confirmedContentHash) {
                    // No actual conflict: the server holds this device's words, or the
                    // words this device last confirmed, so only metadata moved (this
                    // device's own pin or trash, or another device's). Carry on; the
                    // write bumps the server's timestamp. The web compares with the
                    // local hash only.
                    try store.noteServerVersionSeen(noteId: noteId, stamp: try Self.stamp(serverRaw))
                } else {
                    // The web goes on to write when no conflict handler is registered.
                    // iOS always stops here: a write would replace the other words.
                    try store.recordNoteConflict(noteId: noteId, server: serverNote, at: now())
                    return .conflict
                }
            }
        }

        var body = encrypted
        body["title"] = .string("")
        body["content"] = .string("")
        if let pinned = Self.bool(payload["pinned"]) { body["pinned"] = .bool(pinned) }
        if payload.keys.contains("deleted_at") {
            if payload["deleted_at"] is NSNull { body["deleted_at"] = .null }
            if let deletedAt = payload["deleted_at"] as? String { body["deleted_at"] = .string(deletedAt) }
        }
        if let display = payload["display_updated_at"] as? String { body["display_updated_at"] = .string(display) }

        // Write only over the version just read, filtered on its raw `updated_at`. A
        // first sync (no lastSyncedAt) skips the check, so it skips the filter too.
        var base = (serverNote != nil && local.lastSyncedAt != nil) ? serverNote : nil
        var updated: ServerNoteRow?
        var serverOwned = Set<NoteMetadataField>()

        var attempt = 0
        while true {
            updated = try await server.updateNote(id: noteId, body, matchingUpdatedAt: base?.updatedAt)
            guard updated == nil, let currentBase = base else { break }

            // Zero rows under the filter: stale, missing, or a write that landed with its
            // returned row filtered. Re-read to tell them apart. Never reinsert while the
            // row exists.
            guard let current = try await readNoteForWrite(noteId) else { break } // Gone: rebuild below.

            if current.updatedAt == currentBase.updatedAt {
                throw SyncFailure.retryable("Note \(noteId) was unchanged on the server but the write matched no row")
            }
            let contentUnaffected = current.contentHash == payloadHash || current.contentHash == currentBase.contentHash
            if !contentUnaffected {
                try store.recordNoteConflict(noteId: noteId, server: current, at: now())
                return .conflict
            }
            // Only metadata moved. Write once more over the newer version, keeping the
            // metadata it changed.
            if attempt > 0 {
                throw SyncFailure.retryable("Note \(noteId) kept changing on the server during the write")
            }
            for field in NoteMetadataField.allCases where Self.metadata(field, of: current) != Self.metadata(field, of: currentBase) {
                body[field.rawValue] = nil
                serverOwned.insert(field)
            }
            base = current
            attempt += 1
        }

        if let updated {
            // Metadata the body did not send is the server's: another device may have
            // pinned or trashed the note. Take it now rather than at the next pull.
            for field in [NoteMetadataField.pinned, .deletedAt] where body[field.rawValue] == nil {
                serverOwned.insert(field)
            }
            if !serverOwned.isEmpty {
                try store.adoptServerMetadata(noteId: noteId, clientMutationId: entry.clientMutationId, row: updated, fields: serverOwned)
            }
            guard let raw = updated.updatedAt else { throw SyncFailure.refused("Updated note \(noteId) came back with no updated_at") }
            try store.markNoteSynced(noteId: noteId, stamp: try Self.stamp(raw), confirmedHash: .some(updated.contentHash))
            return .processed
        }

        guard let rebuilt = try await reinsert(noteId, overrides: encrypted) else { return .processed }
        try store.markNoteSynced(noteId: noteId, stamp: rebuilt.stamp, confirmedHash: .some(rebuilt.contentHash))
        return .processed
    }

    /// Whether the server row moved since this device last synced the note. With the
    /// raw string stored, the two strings are compared as they are. Without it (a row
    /// synced before migration 2), the web's rule: the server's time after
    /// `lastSyncedAt`.
    private func serverMovedSinceLastSync(serverRaw: String, local: StoredNoteRow) throws -> Bool {
        if let storedRaw = local.serverUpdatedAtRaw { return serverRaw != storedRaw }
        let serverTime = try Self.stamp(serverRaw).milliseconds
        return serverTime > (local.lastSyncedAt ?? 0)
    }

    /// `fetchServerNoteForWrite`: the full row, failing closed on plaintext. iOS also
    /// refuses a row in a format this build cannot open, so no write here replaces a
    /// note this device cannot read.
    private func readNoteForWrite(_ noteId: String) async throws -> ServerNoteRow? {
        guard let row = try await server.note(id: noteId) else { return nil }
        guard row.isLaunchEncrypted else {
            throw SyncFailure.refused("Refusing to store plaintext server note \(noteId)")
        }
        guard row.encryptionVersion == NoteCipher.encryptionVersion else {
            throw SyncFailure.refused("Server note \(noteId) uses an encryption version this build cannot open")
        }
        guard let raw = row.updatedAt, ServerStamp(raw) != nil else {
            throw SyncFailure.refused("Server note \(noteId) has no readable updated_at")
        }
        return row
    }

    private static func metadata(_ field: NoteMetadataField, of row: ServerNoteRow) -> String? {
        switch field {
        case .pinned: return (row.pinned ?? false) ? "true" : "false"
        case .deletedAt: return row.deletedAt
        case .displayUpdatedAt: return row.displayUpdatedAt
        }
    }

    // MARK: Rebuild

    /// `reinsertNoteFromLocalRecord`: rebuilds a row the server lost, from the local
    /// ciphertext. Returns the server's stamp, or nil when there is no local record.
    ///
    /// A null returned row means the row is gone, or the write landed and row-level
    /// security filtered what came back. So it confirms first, and never inserts over a
    /// row that is there. The web treats a failed confirming read as "gone"; iOS throws,
    /// so a read that failed never leads to an insert.
    private func reinsert(_ noteId: String, overrides: WriteBody) async throws -> (stamp: ServerStamp, contentHash: String)? {
        if try await server.noteUpdatedAt(id: noteId) != nil {
            throw SyncFailure.retryable("Note \(noteId) exists on the server but the write returned no row")
        }
        guard let local = try store.note(id: LowercaseUUID(noteId)!) else { return nil }
        try Self.checkLocalRow(local)
        try holdWhileDeletedOnAnotherDevice(noteId)

        var body = WriteBody([
            "id": .string(noteId),
            "title": .string(""),
            "content": .string(""),
            "pinned": .bool(local.pinned),
            "encrypted_payload": .string(local.encryptedPayload),
            "encryption_iv": .string(local.encryptionIv),
            "encryption_version": .integer(local.encryptionVersion),
            "content_hash": .string(local.contentHash),
            "created_at": .string(ServerTimestamp.isoString(milliseconds: local.createdAt)),
            "display_updated_at": .string(ServerTimestamp.isoString(milliseconds: local.updatedAt)),
            "deleted_at": local.deletedAt.map { .string(ServerTimestamp.isoString(milliseconds: $0)) } ?? .null,
        ])
        for (key, value) in overrides.fields { body[key] = value }
        guard case .string(let sentHash)? = body["content_hash"] else {
            throw SyncFailure.refused("Refusing rebuild: no content hash for \(noteId)")
        }

        // Before the insert: a reply lost after it lands must not lose the links.
        try store.requeueNoteTagLinks(noteId: noteId, at: now())
        if let raw = try await server.insertRebuiltNote(body) {
            let stamp = try Self.stamp(raw)
            try store.settleRebuiltNote(noteId: noteId, at: now())
            return (stamp, sentHash)
        }
        if let raw = try await server.noteUpdatedAt(id: noteId) {
            let stamp = try Self.stamp(raw)
            try store.settleRebuiltNote(noteId: noteId, at: now())
            return (stamp, sentHash)
        }
        throw SyncFailure.retryable("Rebuilt note \(noteId) did not appear on the server")
    }

    // MARK: Note metadata and delete

    private func softDeleteNote(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let payload = try Self.payload(entry)
        guard let deletedAt = payload["deletedAt"] as? String, ServerTimestamp.milliseconds(deletedAt) != nil else {
            throw SyncFailure.refused("Refusing soft delete sync: malformed deletedAt for \(entry.entityId)")
        }
        return try await patchNoteOrRebuild(entry, ["deleted_at": .string(deletedAt)], select: "updated_at")
    }

    private func pinNote(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let payload = try Self.payload(entry)
        guard let pinned = Self.bool(payload["pinned"]) else {
            throw SyncFailure.refused("Refusing pin sync: malformed pinned for \(entry.entityId)")
        }
        return try await patchNoteOrRebuild(entry, ["pinned": .bool(pinned)], select: "*")
    }

    /// Soft delete, restore and pin: write the one column; a zero-row write rebuilds the
    /// row from the local record with that column applied.
    /// A second line behind the drain, which never sends a write for a note with an
    /// open conflict (`drainableQueue`): no write may put back a row while its conflict
    /// is open. Resolving replaces the entry (restore queues a create) or removes it.
    private func holdWhileDeletedOnAnotherDevice(_ noteId: String) throws {
        if try store.noteConflict(noteId: noteId) != nil {
            throw SyncFailure.retryable("Note \(noteId) was deleted on another device; held until its conflict is resolved")
        }
    }

    private func patchNoteOrRebuild(_ entry: QueueEntryRow, _ fields: [String: WriteValue], select: String) async throws -> SyncSendOutcome {
        let noteId = try Self.noteId(entry)
        let body = WriteBody(fields)
        if let raw = try await server.patchNote(id: noteId, body, select: select) {
            _ = try Self.stamp(raw)
            // The reply carries no content hash, so this write says nothing about the
            // words on the server. The version this device last saw stays as it was:
            // moving it here would let a content update queued after this one skip its
            // conflict check and overwrite another device's edit.
            if try store.noteConflict(noteId: noteId) != nil {
                // The note stays in conflict. The kept version follows the server's row,
                // so choosing it later does not undo this change. A failed read sends the
                // write again, which is safe.
                guard let row = try await readNoteForWrite(noteId) else {
                    // Another device deleted it right after this write.
                    try store.applyRealtimeNoteDelete(id: noteId, at: now())
                    return .conflict
                }
                try store.refreshNoteConflict(noteId: noteId, server: row)
            }
            try store.markNoteMetadataSynced(noteId: noteId, clientMutationId: entry.clientMutationId)
        } else if let conflict = try store.noteConflict(noteId: noteId), !conflict.serverDeleted, try await server.noteUpdatedAt(id: noteId) == nil {
            // In conflict, and gone from the server since: another device deleted it. It
            // is not put back. The reader decides, and the choice carries the pin.
            try store.applyRealtimeNoteDelete(id: noteId, at: now())
            return .conflict
        } else if let rebuilt = try await reinsert(noteId, overrides: body) {
            // The rebuild wrote this device's own ciphertext, so its version is one
            // this device has seen, holding the hash it sent.
            try store.markNoteSynced(noteId: noteId, stamp: rebuilt.stamp, confirmedHash: .some(rebuilt.contentHash))
        }
        // Neither: no local record, nothing left to send.
        return .processed
    }

    private func deleteNote(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        // A missing row is a successful response with zero rows. Any error is real.
        try await server.deleteNote(id: try Self.noteId(entry))
        return .processed
    }

    // MARK: Tags

    private func createTag(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let tagId = try Self.tagId(entry)
        let (name, color) = try Self.tagFields(entry)

        if let existing = try await server.tagStamp(id: tagId) {
            try store.markTagSynced(tagId: tagId, stamp: try Self.tagStamp(existing, tagId))
            return .processed
        }

        let created: ServerTagVersion?
        do {
            created = try await server.insertTag(WriteBody(["id": .string(tagId), "name": .string(name), "color": .string(color)]))
        } catch let failure as SyncFailure where failure.code == "23505" {
            return try await repairNameClash(localTagId: tagId, name: name, failure: failure)
        }

        if let created {
            try store.markTagSynced(tagId: tagId, stamp: try Self.tagStamp(created, tagId))
            return .processed
        }
        // The web deletes the local tag when the insert returns no row. iOS reads it
        // back first: the insert may have landed with its row filtered.
        if let confirmed = try await server.tagStamp(id: tagId) {
            try store.markTagSynced(tagId: tagId, stamp: try Self.tagStamp(confirmed, tagId))
            return .processed
        }
        throw SyncFailure.retryable("Created tag \(tagId) did not appear on the server")
    }

    /// The plan's name clash repair. The web blocks here.
    private func repairNameClash(localTagId: String, name: String, failure: SyncFailure) async throws -> SyncSendOutcome {
        guard let serverTag = try await server.tag(named: name) else {
            // A 23505 with no tag of that name: the clash was on the id, or the other tag
            // is gone. Retry; the existence check settles it next time.
            throw SyncFailure.retryable("Tag \(localTagId) clashed on create but no tag is named the same")
        }
        if serverTag.id.lowercased() == localTagId {
            try store.markTagSynced(tagId: localTagId, stamp: try Self.tagStamp(serverTag, localTagId))
            return .processed
        }
        // 172-1: the tag holding the name may be one this device has renamed or deleted,
        // with that write not sent yet (a create sorts before it). Adopting it would move
        // the new tag's links onto a tag about to lose the name, or about to go.
        try waitForOwnWrite(holding: name, holder: serverTag.id, waiting: localTagId)
        if try await ownWriteFreed(name, holder: serverTag.id) {
            throw SyncFailure.retryable("Tag \(localTagId) waits: this device's write for tag \(serverTag.id.lowercased()) freed the name; the create goes again")
        }
        guard LowercaseUUID(serverTag.id) != nil else { throw SyncFailure.refused("Server tag id is not a UUID") }
        var adopted = serverTag
        adopted.id = serverTag.id.lowercased()
        try store.repairTagNameClash(localTagId: localTagId, server: adopted, at: now())
        return .processed
    }

    /// Throws when a rename or delete this device has queued for `holder` may free the
    /// name. Pending: a retry, which the drain counts, so after five tries the waiting
    /// entry blocks and cannot hold the queue for ever. Blocked: that write will not go
    /// by itself, so the waiting entry blocks now. Both then wait for "Retry blocked
    /// changes", which sends them in queue order: the create waits again, the rename or
    /// delete goes, then the create lands. Until then the tag lives on this device only.
    private func waitForOwnWrite(holding name: String, holder: String, waiting tagId: String) throws {
        switch try store.queuedTagWrite(tagId: holder) {
        case .pending:
            throw SyncFailure.retryable("Tag \(tagId) waits: this device's queued write for tag \(holder.lowercased()) may free the name")
        case .blocked:
            throw SyncFailure.refused("Tag \(tagId) waits: this device's write for tag \(holder.lowercased()) is blocked and may free the name")
        case nil:
            return
        }
    }

    /// Called when the queue holds no write of this device's for `holder`. The queue
    /// alone is the wrong witness: a rename or delete sent in the same batch removes its
    /// entry when it lands, which can fall between the read of the holder and the look
    /// at the queue. So ask the tag table too. It still holds the name: the holder keeps
    /// it (false). It holds another name: this device renamed it, and the name is free
    /// (true). It does not know the tag: another device's tag, or one this device
    /// deleted, so read the server again, after any such delete has landed.
    private func ownWriteFreed(_ name: String, holder: String) async throws -> Bool {
        if let local = try store.localTagName(tagId: holder) {
            return local != name
        }
        guard let current = try await server.tag(named: name) else { return true }
        return current.id.lowercased() != holder.lowercased()
    }

    private func updateTag(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let tagId = try Self.tagId(entry)
        let (name, color) = try Self.tagFields(entry)
        let returned: ServerTagVersion?
        do {
            returned = try await server.updateTag(id: tagId, WriteBody(["name": .string(name), "color": .string(color)]))
        } catch let failure as SyncFailure where failure.code == "23505" {
            // 172-1: the name may be held by a tag this device renamed or deleted, with
            // that write not sent yet. Wait for it, rather than block.
            guard let holder = try await server.tag(named: name) else {
                // No tag holds the name now: the holder was renamed or deleted after the
                // write was refused. Try again rather than block.
                throw SyncFailure.retryable("Tag \(tagId) waits: this device's rename clashed but no tag holds the name now")
            }
            if holder.id.lowercased() != tagId {
                try waitForOwnWrite(holding: name, holder: holder.id, waiting: tagId)
                if try await ownWriteFreed(name, holder: holder.id) {
                    throw SyncFailure.retryable("Tag \(tagId) waits: this device's write for tag \(holder.id.lowercased()) freed the name; the rename goes again")
                }
            }
            throw failure
        }
        if let updated = returned {
            try store.markTagSynced(tagId: tagId, stamp: try Self.tagStamp(updated, tagId))
            return .processed
        }
        // The web takes zero rows as "deleted on the server" and deletes the local tag.
        // iOS confirms first, so a filtered row is not taken for a deleted one.
        if try await server.tagStamp(id: tagId) != nil {
            throw SyncFailure.retryable("Tag \(tagId) exists on the server but the update returned no row")
        }
        try store.deleteLocalTag(tagId: tagId)
        return .processed
    }

    private func deleteTag(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        try await server.deleteTag(id: try Self.tagId(entry))
        return .processed
    }

    // MARK: Note-tag links

    /// A `23505` (the link is there) is done and a `23503` (its note or tag has not
    /// synced yet) retries; the drain decides both from the code.
    private func addLink(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let (noteId, tagId) = try Self.linkIds(entry)
        try await server.insertNoteTag(noteId: noteId, tagId: tagId)
        return .processed
    }

    private func removeLink(_ entry: QueueEntryRow) async throws -> SyncSendOutcome {
        let (noteId, tagId) = try Self.linkIds(entry)
        try await server.deleteNoteTag(noteId: noteId, tagId: tagId)
        return .processed
    }

    // MARK: Reading entries

    private static func payload(_ entry: QueueEntryRow) throws -> [String: Any] {
        guard let data = entry.payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw SyncFailure.refused("Malformed queue payload for \(entry.entityId)") }
        return object
    }

    private static func noteId(_ entry: QueueEntryRow) throws -> String {
        guard LocalNoteDatabase.isLowercaseUUID(entry.entityId) else { throw SyncFailure.refused("Malformed note id in the queue") }
        return entry.entityId
    }

    private static func tagId(_ entry: QueueEntryRow) throws -> String {
        guard LocalNoteDatabase.isLowercaseUUID(entry.entityId) else { throw SyncFailure.refused("Malformed tag id in the queue") }
        return entry.entityId
    }

    /// A tag name of 1 to 20 UTF-16 units and a `TAG_COLORS` key, or the entry blocks.
    private static func tagFields(_ entry: QueueEntryRow) throws -> (String, String) {
        let payload = try payload(entry)
        guard let name = payload["name"] as? String, !name.isEmpty, name.utf16.count <= 20,
              let color = payload["color"] as? String, TagColor.keys.contains(color)
        else { throw SyncFailure.refused("Refusing tag sync: malformed name or colour for \(entry.entityId)") }
        return (name, color)
    }

    /// The payload must name the same note and tag as the entry id.
    private static func linkIds(_ entry: QueueEntryRow) throws -> (String, String) {
        let payload = try payload(entry)
        guard let parts = LocalNoteDatabase.noteTagParts(entry.entityId),
              payload["noteId"] as? String == parts.noteId,
              payload["tagId"] as? String == parts.tagId
        else { throw SyncFailure.refused("Malformed note-tag entry \(entry.entityId)") }
        return (parts.noteId, parts.tagId)
    }

    /// `requireEncryptedQueuePayload`: empty `title` and `content`, every encryption
    /// field present. Stricter than the web: the version must be one this build writes.
    private static func encryptedFields(_ payload: [String: Any], noteId: String, operation: String) throws -> WriteBody {
        let refusal = SyncFailure.refused("Refusing \(operation) sync for unsafe plaintext note \(noteId)")
        guard (payload["title"] as? String ?? "") == "", (payload["content"] as? String ?? "") == "",
              let ciphertext = payload["encrypted_payload"] as? String, !ciphertext.isEmpty,
              let iv = payload["encryption_iv"] as? String, !iv.isEmpty,
              let hash = payload["content_hash"] as? String, !hash.isEmpty,
              let version = Self.integer(payload["encryption_version"])
        else { throw refusal }
        if payload["title"] != nil, !(payload["title"] is String) { throw refusal }
        if payload["content"] != nil, !(payload["content"] is String) { throw refusal }
        guard version == NoteCipher.encryptionVersion else {
            throw SyncFailure.refused("Refusing \(operation) sync: unsupported encryption version for \(noteId)")
        }
        return WriteBody([
            "encrypted_payload": .string(ciphertext),
            "encryption_iv": .string(iv),
            "encryption_version": .integer(version),
            "content_hash": .string(hash),
        ])
    }

    private static func checkLocalRow(_ row: StoredNoteRow) throws {
        guard row.encryptionVersion == NoteCipher.encryptionVersion else {
            throw SyncFailure.refused("Local note \(row.id) uses an encryption version this build does not write")
        }
    }

    private static func stamp(_ raw: String) throws -> ServerStamp {
        guard let stamp = ServerStamp(raw) else { throw SyncFailure.refused("Unreadable server timestamp") }
        return stamp
    }

    private static func tagStamp(_ tag: ServerTagVersion, _ tagId: String) throws -> ServerStamp {
        guard let raw = tag.serverTime else { throw SyncFailure.refused("Tag \(tagId) came back with no timestamp") }
        return try stamp(raw)
    }

    /// A JSON boolean, not a number that bridges to one.
    private static func isBool(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func bool(_ value: Any?) -> Bool? {
        isBool(value) ? (value as? NSNumber)?.boolValue : nil
    }

    /// A JSON integer, not a boolean or a fraction.
    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !isBool(number) else { return nil }
        return Int(exactly: number.doubleValue)
    }

    private static func string(_ value: WriteValue?) -> String? {
        if case .string(let text) = value { return text }
        return nil
    }
}
