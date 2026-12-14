#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only way to open the "Share as letter" sheet over a made-up note, for
/// screenshots without a server. Compiled out of release builds. The sheet's model runs
/// for real, with a real letter (fresh key and token), against an in-memory table.
///
///     xcrun simctl launch booted com.yidhan.app -LetterGallery link
///
/// States: create (never shared), link (just made), already-shared (live, no link on
/// this phone), revoked, expired, stopped (after Stop sharing), refused (unsynced
/// changes), refused-live (unsynced changes over a live letter, which can still be
/// stopped), clock-ahead (a 30-day letter refused by the cap), offline (the row could
/// not be read). For the expiry change: link-changed (a link just made, its expiry then
/// set to 1 day), changed (a live letter's expiry set to 1 day), offline-live (a live
/// letter while the device is offline), stale (the letter was stopped on another device
/// before the change).
struct LetterGallery: View {
    let state: String
    @State private var model: LetterSheetModel?

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-LetterGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static let noteId = LowercaseUUID("e0000000-0000-4000-8000-0000000000c1")!

    var body: some View {
        Theme.bgPrimary
            .ignoresSafeArea()
            .overlay {
                Text(verbatim: "Fake note behind the sheet")
                    .foregroundStyle(Theme.textSecondary)
            }
            .sheet(item: $model) { model in
                LetterSheet(model: model, revision: 0) {}
                    .privacyCover()
            }
            .task { model = await Self.prepare(state) }
    }

    @MainActor
    private static func prepare(_ state: String) async -> LetterSheetModel {
        let server = GalleryLetterServer(userId: LowercaseUUID("e0000000-0000-4000-8000-0000000000aa")!)
        let source = LetterSource(
            noteId: noteId,
            title: "Fake letter to a friend",
            content: "<p>Fake words for the gallery.</p>",
            tags: [LetterTag(name: "quiet", color: "sage")],
            contentHash: "fake-hash"
        )
        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let ends = now.addingTimeInterval(5 * 86_400)
        func row(revoked: Bool = false, ends: Date = ends) -> LetterRow {
            LetterRow(id: "fake-row", noteId: noteId.value, token: "FakeGalleryToken000000", expiresAt: iso.string(from: ends),
                      revokedAt: revoked ? iso.string(from: now) : nil, encryptedPayload: "ZmFrZQ==", iv: "ZmFrZWZha2VmYWtl", encryptionVersion: 1)
        }
        switch state {
        case "already-shared", "refused-live", "changed", "offline-live", "stale": server.row = row()
        case "revoked": server.row = row(revoked: true)
        case "expired": server.row = row(ends: now.addingTimeInterval(-2 * 86_400))
        case "offline": server.failReads = true
        case "clock-ahead": server.refuseExpiry = true
        default: break
        }
        let model = LetterSheetModel(
            noteId: noteId,
            server: server,
            origin: LetterOrigin(host: "yidhan.vercel.app")!,
            source: { state.hasPrefix("refused") ? .refused(.notSynced) : .ready(source) },
            keyHolder: nil,
            isOffline: { state == "offline-live" }
        )
        switch state {
        case "link", "stopped", "link-changed":
            await model.load()
            model.includesTitle = true
            await model.create()
            if state == "stopped" { await model.revoke() }
            if state == "link-changed" { await model.changeExpiry(to: .oneDay) }
        case "changed":
            await model.load()
            await model.changeExpiry(to: .oneDay)
        case "stale":
            await model.load()
            if let current = server.row {
                server.row = LetterRow(id: current.id, noteId: current.noteId, token: current.token, expiresAt: current.expiresAt, revokedAt: iso.string(from: now),
                                       encryptedPayload: current.encryptedPayload, iv: current.iv, encryptionVersion: current.encryptionVersion)
            }
            await model.changeExpiry(to: .thirtyDays)
        case "clock-ahead":
            await model.load()
            model.expiry = .thirtyDays
            await model.create()
        default:
            break
        }
        return model
    }
}

/// One `note_shares` row in memory. Nothing is sent anywhere.
private final class GalleryLetterServer: LetterServer, @unchecked Sendable {
    let userId: LowercaseUUID
    private let lock = NSLock()
    private var stored: LetterRow?
    var failReads = false
    var refuseExpiry = false

    init(userId: LowercaseUUID) {
        self.userId = userId
    }

    var row: LetterRow? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func letter(noteId: LowercaseUUID) async throws -> LetterRow? {
        if failReads { throw LetterFailure.offline }
        return row
    }

    func insertLetter(noteId: LowercaseUUID, _ write: LetterWrite) async throws -> LetterRow {
        try save(id: "fake-row", noteId: noteId, write)
    }

    func replaceLetter(id: String, token: String, _ write: LetterWrite) async throws -> LetterRow {
        guard row?.id == id, row?.token == token else { throw LetterFailure.rowChanged }
        return try save(id: id, noteId: LowercaseUUID(row?.noteId ?? "") ?? LetterGalleryIds.note, write)
    }

    func revokeLetter(noteId: LowercaseUUID, token: String, at time: String) async throws {
        guard let current = row, current.token == token, current.revokedAt == nil else { return }
        row = LetterRow(id: current.id, noteId: current.noteId, token: current.token, expiresAt: current.expiresAt, revokedAt: time,
                        encryptedPayload: current.encryptedPayload, iv: current.iv, encryptionVersion: current.encryptionVersion)
    }

    func changeLetterExpiry(noteId: LowercaseUUID, token: String, _ change: LetterExpiryChange) async throws -> LetterRow {
        guard let current = row, current.token == token, current.revokedAt == nil,
              (ServerTimestamp.milliseconds(current.expiresAt) ?? .min) > (ServerTimestamp.milliseconds(change.liveAfter) ?? .max) else {
            throw LetterFailure.rowChanged
        }
        let saved = LetterRow(id: current.id, noteId: current.noteId, token: current.token, expiresAt: change.expiresAt, revokedAt: nil,
                              encryptedPayload: current.encryptedPayload, iv: current.iv, encryptionVersion: current.encryptionVersion)
        row = saved
        return saved
    }

    private func save(id: String, noteId: LowercaseUUID, _ write: LetterWrite) throws -> LetterRow {
        if refuseExpiry { throw LetterFailure.expiryTooLong }
        let saved = LetterRow(id: id, noteId: noteId.value, token: write.token.value, expiresAt: write.expiresAt, revokedAt: nil,
                              encryptedPayload: write.encrypted.ciphertext, iv: write.encrypted.iv, encryptionVersion: write.encrypted.version)
        row = saved
        return saved
    }
}

private enum LetterGalleryIds {
    static let note = LowercaseUUID("e0000000-0000-4000-8000-0000000000c1")!
}
#endif
