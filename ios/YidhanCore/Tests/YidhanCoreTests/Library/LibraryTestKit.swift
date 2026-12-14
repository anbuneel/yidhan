import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

// Shared by the library tests. Every note, title and id here is fake.

/// Answers library pulls from a script, and can hold a pull until the test opens it.
final class FakeNotePuller: NotePuller, @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<PulledRows, any Error> = .success(PulledRows(notes: []))
    private var answers: [Result<PulledRows, any Error>] = []
    private var gates: [Int: Gate] = [:]
    private var count = 0
    private var users: [LowercaseUUID] = []

    /// Every pull gets these rows, unless `then(_:)` queued others.
    func rows(_ rows: PulledRows) {
        lock.withLock { answer = .success(rows) }
    }

    func fail(_ error: any Error) {
        lock.withLock { answer = .failure(error) }
    }

    /// The next pulls get these answers in order, then the standing answer.
    func then(_ results: Result<PulledRows, any Error>...) {
        lock.withLock { answers.append(contentsOf: results) }
    }

    /// Pull number `number`, from 1, waits at `gate` after it took its answer.
    func hold(pull number: Int, at gate: Gate) {
        lock.withLock { gates[number] = gate }
    }

    var pullCount: Int { lock.withLock { count } }
    var pulledFor: [LowercaseUUID] { lock.withLock { users } }

    func pull(for userId: LowercaseUUID) async throws -> PulledRows {
        let (number, result, gate): (Int, Result<PulledRows, any Error>, Gate?) = lock.withLock {
            count += 1
            users.append(userId)
            let result = answers.isEmpty ? answer : answers.removeFirst()
            return (count, result, gates[count])
        }
        _ = number
        if let gate { await gate.pass() }
        return try result.get()
    }
}

enum LibraryRows {
    /// A note row encrypted under `keys` for `userId`, as the web stores it.
    static func encrypted(
        id: String,
        title: String,
        content: String,
        keys: MasterKey,
        userId: LowercaseUUID,
        storedUserId: String? = nil,
        pinned: Bool = false,
        deletedAt: String? = nil,
        updatedAt: String = "2026-12-13T09:00:00.123456+00:00",
        aadNoteId: String? = nil
    ) -> ServerNoteRow {
        let note = try! ValidatedNote(title: title, content: content)
        // A row sealed for another note id has a mismatched AAD.
        let sealed = try! NoteCipher.encrypt(note, noteId: uuid(aadNoteId ?? id), userId: userId, keys: keys)
        return ServerNoteRow(
            id: id,
            userId: storedUserId ?? userId.value,
            title: "",
            content: "",
            encryptedPayload: sealed.ciphertext,
            encryptionIv: sealed.iv,
            encryptionVersion: sealed.version,
            contentHash: sealed.contentHash,
            pinned: pinned,
            deletedAt: deletedAt,
            createdAt: "2026-12-01T09:00:00+00:00",
            updatedAt: updatedAt
        )
    }

    /// A row with no encryption, the text in the plaintext columns.
    static func plaintext(id: String, userId: LowercaseUUID, deletedAt: String? = nil) -> ServerNoteRow {
        ServerNoteRow(
            id: id,
            userId: userId.value,
            title: "A plaintext title",
            content: "<p>Plaintext body that must never be shown.</p>",
            deletedAt: deletedAt,
            createdAt: "2026-12-01T09:00:00+00:00",
            updatedAt: "2026-12-13T09:00:00+00:00"
        )
    }

    /// An encrypted row with one bit of its ciphertext changed, so it does not open.
    static func corrupted(id: String, keys: MasterKey, userId: LowercaseUUID) -> ServerNoteRow {
        var row = encrypted(id: id, title: "Corrupted", content: "<p>Gone</p>", keys: keys, userId: userId)
        row.encryptedPayload = flippingBit(row.encryptedPayload!, byte: 3)
        return row
    }

    static let ids = [
        "a0000000-0000-4000-8000-000000000001",
        "a0000000-0000-4000-8000-000000000002",
        "a0000000-0000-4000-8000-000000000003",
        "a0000000-0000-4000-8000-000000000004",
        "a0000000-0000-4000-8000-000000000005",
    ]
}

extension SessionHarness {
    /// The named account's keys, as a separate copy, for sealing test rows.
    func keys(_ name: String) -> MasterKey { account(name).masterKey }
    func userId(_ name: String) -> LowercaseUUID { uuid(account(name).userId) }

    /// Two plain notes for the named account.
    func twoNotes(_ name: String) -> PulledRows {
        let keys = keys(name)
        let userId = userId(name)
        return PulledRows(notes: [
            LibraryRows.encrypted(id: LibraryRows.ids[0], title: "First fake note", content: "<p>One</p>", keys: keys, userId: userId),
            LibraryRows.encrypted(id: LibraryRows.ids[1], title: "Second fake note", content: "<p>Two</p>", keys: keys, userId: userId),
        ])
    }
}

extension Library.State {
    var failure: LibraryFailure? {
        if case .failed(let failure) = self { return failure }
        return nil
    }

    var isIdle: Bool { self == .idle }
}
