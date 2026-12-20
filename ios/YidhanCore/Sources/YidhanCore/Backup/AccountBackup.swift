import Foundation

/// The `.yidhan` backup the phone writes (173-1): the web's version 2 account export
/// (`exportFullAccountData` in `src/utils/exportImport.ts`), sealed by `EncryptedBackup`
/// under a backup passphrase.
///
/// - The payload has the web's fields in the web's order and the web's bytes
///   (`JSON.stringify(data, null, 2)`): `version`, `exportedAt`, `profile`, `notes`,
///   `tags`, `shareLinks`. Notes and tags are written exactly as the JSON export writes
///   them (`LibraryExporter`).
/// - `profile` and `shareLinks`: the importer reads neither. The phone does not hold the
///   account's email or name, or its list of letters, so it writes
///   `{ "displayName": null, "email": "" }` and `[]`, the values the web writes for an
///   account with none.
/// - A locked note (`decryptionFailed`) is left out and counted, as the web does.
/// - Each file stays inside what the web's import screen accepts: 10 MiB for the sealed
///   file (`MAX_IMPORT_FILE_SIZE`, checked before the file is opened) and 1,000 notes
///   (`MAX_IMPORT_NOTES`). A larger library is split into parts, each sealed on its own
///   with a fresh salt, under the same passphrase. Each part restores on its own with its
///   notes' tags. The web's own backup is one file however large, and its import screen
///   refuses one over 10 MiB (#175); a backup that will not restore is not a backup, so
///   the phone splits instead.
public enum AccountBackupWriter {
    public struct Limits: Equatable, Sendable {
        public var maxNotes: Int
        /// The sealed file's byte size.
        public var maxFileBytes: Int

        public init(maxNotes: Int, maxFileBytes: Int) {
            self.maxNotes = maxNotes
            self.maxFileBytes = maxFileBytes
        }

        public static let web = Limits(maxNotes: BackupRestorePlan.maxNotes, maxFileBytes: BackupRestore.maxFileByteCount)
    }

    /// The payloads, before sealing. `oversized` holds the indexes of parts that are over
    /// the limit: a single note too large for any file. Notes are capped at 500,000
    /// UTF-16 units, so in practice this never happens.
    struct Payloads {
        var parts: [(data: Data, noteCount: Int)]
        var oversized: Set<Int>
        var noteCount: Int
        var lockedCount: Int
    }

    /// Builds and seals the backup. Runs Argon2id once per file: call it off the main
    /// thread. Checks `isCancelled` between notes and between files, and throws
    /// `CancellationError` when it is true; nothing is returned then.
    public static func write(
        _ notes: [LibraryNote],
        passphrase: String,
        exportedAt: Date,
        timeZone: TimeZone = .current,
        limits: Limits = .web,
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> LibraryExport {
        try write(notes, passphrase: passphrase, exportedAt: exportedAt, timeZone: timeZone, limits: limits, isCancelled: isCancelled) { payload, passphrase in
            try EncryptedBackup.create(payload: payload, passphrase: passphrase)
        }
    }

    static func write(
        _ notes: [LibraryNote],
        passphrase: String,
        exportedAt: Date,
        timeZone: TimeZone,
        limits: Limits,
        isCancelled: () -> Bool,
        seal: (Data, String) throws -> Data
    ) throws -> LibraryExport {
        let payloads = try self.payloads(notes, exportedAt: exportedAt, limits: limits, isCancelled: isCancelled)
        let baseName = LibraryExporter.fileBaseName(exportedAt, timeZone: timeZone)
        var files: [ExportFile] = []
        for (index, part) in payloads.parts.enumerated() {
            if isCancelled() { throw CancellationError() }
            let sealed = try seal(part.data, passphrase)
            if isCancelled() { throw CancellationError() }
            let name = payloads.parts.count == 1
                ? "\(baseName)\(EncryptedBackup.fileExtension)"
                : "\(baseName)-part-\(index + 1)-of-\(payloads.parts.count)\(EncryptedBackup.fileExtension)"
            files.append(ExportFile(name: name, data: sealed, noteCount: part.noteCount, isOverSizeLimit: payloads.oversized.contains(index)))
        }
        return LibraryExport(files: files, noteCount: payloads.noteCount, lockedCount: payloads.lockedCount, oversizedCount: payloads.oversized.count)
    }

    /// The version 2 payloads, split so each sealed file is inside `limits`.
    static func payloads(_ notes: [LibraryNote], exportedAt: Date, limits: Limits, isCancelled: () -> Bool) throws -> Payloads {
        try payloads(
            notes, exportedAt: exportedAt, account: nil, maxNotes: limits.maxNotes,
            maxPayloadBytes: maxPayloadByteCount(forFileBytes: limits.maxFileBytes), isCancelled: isCancelled
        )
    }

    /// The version 2 payloads, split so each has at most `maxNotes` notes and
    /// `maxPayloadBytes` bytes. With `account` nil (a backup), `profile` and `shareLinks`
    /// are empty and `tags` lists the exported notes' tags, and no note to export means no
    /// part. With `account` (the account export, 173-2), they are the account's
    /// (`AccountExportWriter`), and no note to export means one part with an empty note
    /// list. Every part carries the same profile, tags and share links.
    static func payloads(
        _ notes: [LibraryNote],
        exportedAt: Date,
        account: AccountExportDetails?,
        maxNotes: Int,
        maxPayloadBytes: Int,
        isCancelled: () -> Bool
    ) throws -> Payloads {
        let exportable = notes.filter { !$0.decryptionFailed }
        let lockedCount = notes.count - exportable.count
        // The account export is written with no notes, as the web's is: it still holds
        // the profile, tags and share links. A backup of no notes is not written.
        guard !exportable.isEmpty || account != nil else {
            return Payloads(parts: [], oversized: [], noteCount: 0, lockedCount: lockedCount)
        }

        let stamp = WebTimestamp.string(exportedAt)
        let head = Array("{\n  \"version\": 2,\n  \"exportedAt\": ".utf8) + WebJSON.string(stamp)
            + Array(",\n  \"profile\": ".utf8) + AccountExportWriter.profileSection(account?.profile)
            + Array(",\n  \"notes\": ".utf8)
        let tags = account.map { AccountExportWriter.tags($0.tags, exportable) } ?? LibraryExporter.tags(of: exportable)
        let tail = Array(",\n  \"tags\": ".utf8) + LibraryExporter.tagsSection(tags)
            + Array(",\n  \"shareLinks\": ".utf8) + AccountExportWriter.shareLinksSection(account?.shareLinks ?? [], notes: notes)
            + Array("\n}".utf8)
        let limits = (maxNotes: maxNotes, maxBytes: maxPayloadBytes)

        var parts: [[[UInt8]]] = []
        var current: [[UInt8]] = []
        var currentBytes = 0
        var oversized: Set<Int> = []
        for note in exportable {
            if isCancelled() { throw CancellationError() }
            let chunk = LibraryExporter.noteChunk(note, exportedAt: stamp)
            if !current.isEmpty {
                let grown = LibraryExporter.fileSize(head: head, tail: tail, noteBytes: currentBytes + chunk.count, noteCount: current.count + 1)
                if current.count + 1 > limits.maxNotes || grown > limits.maxBytes {
                    parts.append(current)
                    current = []
                    currentBytes = 0
                }
            }
            current.append(chunk)
            currentBytes += chunk.count
            if current.count == 1, LibraryExporter.fileSize(head: head, tail: tail, noteBytes: chunk.count, noteCount: 1) > limits.maxBytes {
                oversized.insert(parts.count)
                parts.append(current)
                current = []
                currentBytes = 0
            }
        }
        if !current.isEmpty || parts.isEmpty { parts.append(current) }

        return Payloads(
            parts: parts.map { (Data(LibraryExporter.assemble(head: head, tail: tail, notes: $0)), $0.count) },
            oversized: oversized,
            noteCount: exportable.count,
            lockedCount: lockedCount
        )
    }

    /// The largest payload whose sealed file is at most `fileBytes`. The envelope around
    /// the ciphertext has a fixed size: every value in it but the ciphertext has a fixed
    /// length (a 24-character date, a 24-character salt, a 16-character IV, the fixed
    /// KDF numbers). The ciphertext is the payload plus a 16-byte tag, in base64.
    static func maxPayloadByteCount(forFileBytes fileBytes: Int) -> Int {
        let room = fileBytes - envelopeOverhead
        guard room > 0 else { return 0 }
        // base64 of n bytes is 4 * ceil(n / 3) characters.
        let sealedBytes = (room / 4) * 3
        return max(0, sealedBytes - AESGCM.tagByteCount)
    }

    /// The envelope's bytes with an empty ciphertext.
    static let envelopeOverhead: Int = EncryptedBackup.envelopeText(
        createdAt: WebTimestamp.string(Date(timeIntervalSince1970: 0)),
        saltText: Base64.encode(Data(count: EncryptedBackup.saltByteCount)),
        kdf: EncryptedBackup.writeParameters,
        ivText: Base64.encode(Data(count: AESGCM.ivByteCount)),
        ciphertextText: ""
    ).utf8.count

    /// The size of a sealed file for a payload of `payloadBytes`.
    static func sealedFileByteCount(payloadBytes: Int) -> Int {
        envelopeOverhead + 4 * ((payloadBytes + AESGCM.tagByteCount + 2) / 3)
    }
}
