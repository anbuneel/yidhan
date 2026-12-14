#if DEBUG
import Foundation
@testable import YidhanCore
@testable import YidhanStore

// A live letter's expiry, in the app against the in-memory server. Part of
// `-SyncSelfCheck`. The sheet is built as the note screen builds it
// (`SyncedNotes.letterSheet`), over the real session, store and note screen, and a
// `note_shares` table held in memory.
extension SyncSelfCheck {
    func letterExpiry(_ seed: SyncLab) async throws -> String? {
        let table = InMemoryLetterTable(userId: SyncLab.user)
        let lab = SyncLab(keys: seed.keys, letters: table)
        defer { lab.cleanUp() }
        let (session, notes) = try await open(lab)

        let id = UUID().uuidString.lowercased()
        _ = try lab.server.otherDeviceSaves(id, title: "Fake letter title", html: "<p>Fake letter words</p>", keys: lab.keys)
        await session.syncAndWait()
        guard let noteId = LowercaseUUID(id), notes.model(for: noteId) != nil else { throw Failure(description: "the note did not open") }
        try expect(notes.sharesLetters, "no share control")
        guard let sheet = notes.letterSheet(for: noteId) else { throw Failure(description: "no sheet") }

        await sheet.load()
        await sheet.create()
        guard let link = sheet.link, let made = table.row else { throw Failure(description: "no letter: \(String(describing: sheet.problem))") }
        let noteRow = lab.server.row(id)
        let noteWrites = lab.server.noteWrites.count

        // Change the expiry to 1 day.
        try expect(sheet.mayChangeExpiry, "no control on a live letter")
        await sheet.changeExpiry(to: .oneDay)
        guard let changed = table.row else { throw Failure(description: "the row is gone") }
        try expect(sheet.problem == nil, "problem \(String(describing: sheet.problem))")
        try expect(changed.expiresAt != made.expiresAt, "the expiry did not change")
        try expect(changed.isSameLetter(as: made) && changed.revokedAt == nil, "more than the expiry changed")
        try expect(sheet.row?.expiresAt == changed.expiresAt, "the sheet does not show the server's expiry")
        try expect(sheet.link == link, "the link changed")
        try expect(lab.server.row(id) == noteRow && lab.server.noteWrites.count == noteWrites, "the note was written")

        // The same link opens after the change.
        guard let url = URL(string: link), let parsed = LetterLink.parse(url: url), let stored = table.open(token: parsed.token.value) else {
            throw Failure(description: "the link does not open after the change")
        }
        let letter = try LetterCipher.decrypt(stored, token: parsed.token, key: parsed.key)
        try expect(letter.title == "Fake letter title" && letter.content == "<p>Fake letter words</p>", "the link opens other words")

        // A tap on the choice already selected renews the letter: one request.
        try expect(sheet.expiry == .oneDay, "1 day is not selected")
        let beforeRenew = table.requestCount
        await sheet.changeExpiry(to: sheet.expiry)
        guard let renewed = table.row else { throw Failure(description: "the row is gone") }
        try expect(table.requestCount == beforeRenew + 1, "the selected choice sent \(table.requestCount - beforeRenew) requests")
        try expect(sheet.problem == nil && renewed.expiresAt != changed.expiresAt, "the selected choice did not renew")
        try expect(sheet.row?.expiresAt == renewed.expiresAt, "the sheet does not show the renewed expiry")

        // Offline: the control is off and a tap sends nothing.
        lab.reachability.report(false)
        await SyncLab.until { session.networkOffline }
        try expect(!sheet.mayChangeExpiry, "the control works offline")
        let sent = table.requestCount
        await sheet.changeExpiry(to: .thirtyDays)
        try expect(table.requestCount == sent, "a request was sent offline")
        lab.reachability.report(true)
        await SyncLab.until { !session.networkOffline }

        // End the letter. The link stops opening, and no change brings it back.
        await sheet.revoke()
        try expect(sheet.notice == .stopped, "not stopped: \(String(describing: sheet.problem))")
        try expect(table.open(token: parsed.token.value) == nil, "the link still opens")
        try expect(!sheet.mayChangeExpiry, "a stopped letter offers the control")
        await sheet.changeExpiry(to: .thirtyDays)
        try expect(table.open(token: parsed.token.value) == nil, "a change opened the letter again")
        sheet.close()
        return "expiry set to 1 day, renewed on the selected choice, same link opened, offline sent nothing, letter ended"
    }
}

/// One `note_shares` row in memory, with the rules the database and the requests
/// enforce: the owner's rows only, the 30-day cap, and the change filters. Nothing is
/// sent anywhere.
final class InMemoryLetterTable: LetterServer, @unchecked Sendable {
    let userId: LowercaseUUID
    private let lock = NSLock()
    private var stored: LetterRow?
    private var requests = 0

    init(userId: LowercaseUUID) {
        self.userId = userId
    }

    var row: LetterRow? { lock.withLock { stored } }
    var requestCount: Int { lock.withLock { requests } }

    /// `fetch_shared_note`: the stored letter while it is live.
    func open(token: String) -> EncryptedLetter? {
        lock.withLock {
            guard let row = stored, row.token == token, row.state(now: Date()).isLive else { return nil }
            return EncryptedLetter(ciphertext: row.encryptedPayload, iv: row.iv, version: row.encryptionVersion)
        }
    }

    private func count() { lock.withLock { requests += 1 } }

    private static func ms(_ text: String) -> Int64 { ServerTimestamp.milliseconds(text) ?? .max }

    private static func withinCap(_ expiresAt: String) -> Bool {
        ms(expiresAt) <= Int64((Date().timeIntervalSince1970 + 30 * 86_400) * 1000)
    }

    func letter(noteId: LowercaseUUID) async throws -> LetterRow? {
        count()
        return lock.withLock { stored?.noteId == noteId.value ? stored : nil }
    }

    func insertLetter(noteId: LowercaseUUID, _ write: LetterWrite) async throws -> LetterRow {
        count()
        return try lock.withLock {
            guard stored == nil else { throw LetterFailure.alreadyExists }
            guard Self.withinCap(write.expiresAt) else { throw LetterFailure.expiryTooLong }
            let row = LetterRow(id: UUID().uuidString.lowercased(), noteId: noteId.value, token: write.token.value, expiresAt: write.expiresAt,
                                revokedAt: nil, encryptedPayload: write.encrypted.ciphertext, iv: write.encrypted.iv, encryptionVersion: write.encrypted.version)
            stored = row
            return row
        }
    }

    func replaceLetter(id: String, token: String, _ write: LetterWrite) async throws -> LetterRow {
        count()
        return try lock.withLock {
            guard let current = stored, current.id == id, current.token == token else { throw LetterFailure.rowChanged }
            guard Self.withinCap(write.expiresAt) else { throw LetterFailure.expiryTooLong }
            let row = LetterRow(id: id, noteId: current.noteId, token: write.token.value, expiresAt: write.expiresAt, revokedAt: nil,
                                encryptedPayload: write.encrypted.ciphertext, iv: write.encrypted.iv, encryptionVersion: write.encrypted.version)
            stored = row
            return row
        }
    }

    func revokeLetter(noteId: LowercaseUUID, token: String, at time: String) async throws {
        count()
        lock.withLock {
            guard let current = stored, current.noteId == noteId.value, current.token == token, current.revokedAt == nil else { return }
            stored = LetterRow(id: current.id, noteId: current.noteId, token: current.token, expiresAt: current.expiresAt, revokedAt: time,
                               encryptedPayload: current.encryptedPayload, iv: current.iv, encryptionVersion: current.encryptionVersion)
        }
    }

    func changeLetterExpiry(noteId: LowercaseUUID, token: String, _ change: LetterExpiryChange) async throws -> LetterRow {
        count()
        return try lock.withLock {
            guard let current = stored, current.noteId == noteId.value, current.token == token, current.revokedAt == nil,
                  Self.ms(current.expiresAt) > Self.ms(change.liveAfter) else { throw LetterFailure.rowChanged }
            guard Self.withinCap(change.expiresAt) else { throw LetterFailure.expiryTooLong }
            let row = LetterRow(id: current.id, noteId: current.noteId, token: current.token, expiresAt: change.expiresAt, revokedAt: nil,
                                encryptedPayload: current.encryptedPayload, iv: current.iv, encryptionVersion: current.encryptionVersion)
            stored = row
            return row
        }
    }
}
#endif
