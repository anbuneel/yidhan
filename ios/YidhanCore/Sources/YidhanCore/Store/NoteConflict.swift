import CryptoKit
import Foundation
import SwiftSoup

// Conflict previews and conflict copies (milestone 168, session 4).
//
// Web reference: `EncryptedConflictModal.tsx` (decrypt both versions in memory),
// `ConflictModal.tsx` (the choices and their wording), `conflictPreview.ts` (paragraph
// changes and word counts) and `resolveConflict` in `src/hooks/useSyncEngine.ts` (the
// copy of the unchosen version). The store side of a resolve is `SyncConflictStore.swift`
// in YidhanStore.
//
// Nothing here writes. Decrypted text lives only in these values, in memory.

/// The web's three choices (`'local' | 'server' | 'both'`).
public enum NoteConflictChoice: String, CaseIterable, Sendable {
    /// Keep this device's version. On a delete conflict: restore the note.
    case local
    /// Keep the other device's version. On a delete conflict: accept the deletion.
    case server
    /// Keep both as separate notes. On a delete conflict: keep a copy instead.
    case both
}

/// One side of a conflict, as this device can read it.
public enum NoteConflictVersion: Equatable, Sendable {
    case opened(title: String, content: String)
    /// The ciphertext did not open here: a wrong or wiped key, a format this build does
    /// not know, or damage. Shown as locked. Never dropped, never saved over, never
    /// copied as an empty note.
    case locked
    /// The other device deleted the note (the web's `hard_deleted` server version).
    case deleted

    public var isOpened: Bool {
        if case .opened = self { return true }
        return false
    }
}

/// What a conflict preview showed: the kind of conflict, the other version kept, and
/// this device's version. A resolve takes it back and refuses with `conflictChanged`
/// when the stored conflict or the local note no longer matches, before anything is
/// written. So a choice is never applied to a conflict the reader did not see: a
/// realtime delete that replaces an open content conflict, or an edit made since.
public struct NoteConflictToken: Hashable, Sendable {
    public let serverDeleted: Bool
    public let serverContentHash: String?
    /// The other version is in the trash. Its time is not here: a pin of this note, sent
    /// while the screen is open, moves it and changes nothing the reader chose from.
    public let serverFaded: Bool
    public let localContentHash: String
    public let localUpdatedAt: Int64
    public let localSyncStatus: String

    public init(serverDeleted: Bool, serverContentHash: String?, serverFaded: Bool = false, localContentHash: String, localUpdatedAt: Int64, localSyncStatus: String) {
        self.serverDeleted = serverDeleted
        self.serverContentHash = serverContentHash
        self.serverFaded = serverFaded
        self.localContentHash = localContentHash
        self.localUpdatedAt = localUpdatedAt
        self.localSyncStatus = localSyncStatus
    }
}

/// Both versions of a note in conflict, decrypted in memory for the conflict screen.
public struct NoteConflictPreview: Equatable, Sendable {
    public let noteId: LowercaseUUID
    public let local: NoteConflictVersion
    public let server: NoteConflictVersion
    /// This device's last edit, in milliseconds (`localUpdatedAt || updatedAt`).
    public let localEditedAt: Int64
    /// The other version's `updated_at`, in milliseconds. Nil on a delete conflict.
    public let serverUpdatedAt: Int64?
    /// What this preview showed. The store sets it; pass it to the resolve.
    public internal(set) var token: NoteConflictToken?

    public init(noteId: LowercaseUUID, local: NoteConflictVersion, server: NoteConflictVersion, localEditedAt: Int64, serverUpdatedAt: Int64?) {
        self.noteId = noteId
        self.local = local
        self.server = server
        self.localEditedAt = localEditedAt
        self.serverUpdatedAt = serverUpdatedAt
    }

    /// Decrypts both versions. `server` nil means the other device deleted the note. A
    /// version that will not open reads as `.locked`; a plaintext row throws, as every
    /// read does.
    public static func open(
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        local: StoredNoteFields,
        server: StoredNoteFields?,
        localEditedAt: Int64,
        serverUpdatedAt: Int64?,
        keys: MasterKey
    ) throws(PlaintextNoteError) -> NoteConflictPreview {
        func version(_ fields: StoredNoteFields) throws(PlaintextNoteError) -> NoteConflictVersion {
            let read = try NoteCipher.read(fields, noteId: noteId, userId: userId, keys: keys)
            return read.decryptionFailed ? .locked : .opened(title: read.title, content: read.content)
        }
        let localVersion = try version(local)
        let serverVersion: NoteConflictVersion = try server.map { fields throws(PlaintextNoteError) in try version(fields) } ?? .deleted
        return NoteConflictPreview(noteId: noteId, local: localVersion, server: serverVersion, localEditedAt: localEditedAt, serverUpdatedAt: serverUpdatedAt)
    }

    /// The same preview, carrying what it showed.
    public func showing(_ token: NoteConflictToken) -> NoteConflictPreview {
        var copy = self
        copy.token = token
        return copy
    }

    public var isDeleteConflict: Bool { server == .deleted }

    /// Whether a choice can go ahead without losing a version. iOS refuses, before
    /// anything is written:
    /// - any choice that would copy a version that did not open (the web throws on the
    ///   decrypt for the same reason: "never discard an unreadable opposite version");
    /// - keeping this device's version when it did not open, because that queues it for
    ///   upload, and a locked note is never queued for upload.
    /// Keeping the other device's version when it did not open is allowed: it is stored
    /// as the server holds it and shows as a locked card, and this device's version
    /// becomes the copy.
    public func allows(_ choice: NoteConflictChoice) -> Bool {
        switch (choice, isDeleteConflict) {
        case (.local, false): return local.isOpened && server.isOpened
        case (.server, false), (.both, false): return local.isOpened
        case (.local, true), (.both, true): return local.isOpened
        // Accepting a deletion copies nothing, as on the web.
        case (.server, true): return true
        }
    }
}

/// The copy of the unchosen version a resolve saves first.
public enum NoteConflictCopy {
    /// The web's suffixes: `' (conflict copy)'` when one version is chosen, `' (copy)'`
    /// when both are kept.
    public static let conflictCopySuffix = " (conflict copy)"
    public static let keepBothSuffix = " (copy)"

    /// The copy's id, the same on every attempt for one version of one note: a resolve
    /// that saved its copy and then failed or crashed finds the copy and does not make a
    /// second (the web keeps the same guard in memory, `writtenConflictCopies`). A
    /// version-8 UUID from SHA-256 over the note id and the copied ciphertext, lowercase.
    public static func copyId(sourceNoteId: LowercaseUUID, copiedCiphertext: String) -> LowercaseUUID {
        let digest = Array(SHA256.hash(data: Data("yidhan-conflict-copy:v1:\(sourceNoteId.value):\(copiedCiphertext)".utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return LowercaseUUID(uuid)
    }

    /// The copy's title: the web's rule. Cut the title so title and suffix fit in 200
    /// UTF-16 code units, drop a high surrogate the cut left at the end, add the suffix.
    /// The web does not cut for `' (copy)'`, so a 200-unit title makes a copy no web save
    /// can keep; iOS cuts for both.
    public static func title(_ title: String, suffix: String) -> String {
        let room = max(0, NoteValidation.maxTitleUTF16Count - suffix.utf16.count)
        var units = Array(title.utf16.prefix(room))
        if let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
        return String(decoding: units, as: UTF16.self) + suffix
    }

    /// Encrypts a copy of an opened version as a new note under `copyId`, ready for the
    /// store. Throws before anything is written: `.locked` for a wiped key or another
    /// user's key, `.contentTooLong` for a body over the cap.
    public static func prepare(
        title: String,
        content: String,
        suffix: String,
        copyId: LowercaseUUID,
        userId: LowercaseUUID,
        keys: MasterKey,
        keysUserId: LowercaseUUID,
        now: Date
    ) throws(NoteSaveError) -> NoteWrite {
        guard keysUserId == userId, !keys.isWiped else { throw .locked }
        let validated: ValidatedNote
        do {
            validated = try ValidatedNote(title: Self.title(title, suffix: suffix), content: content)
        } catch .titleTooLong {
            throw .titleTooLong
        } catch {
            throw .contentTooLong
        }
        do {
            let encrypted = try NoteCipher.encrypt(validated, noteId: copyId, userId: userId, keys: keys)
            return NoteWrite(noteId: copyId, userId: userId, encrypted: encrypted, isNewNote: true, savedAt: now)
        } catch {
            throw .locked
        }
    }
}

/// `conflictPreview.ts`: the paragraphs of a note body, what changed between two
/// versions, and a word count.
public enum ConflictText {
    /// The text of each innermost block (`p`, headings, `li`, `pre`, `blockquote`),
    /// trimmed, empty ones dropped. A body with no blocks is one paragraph.
    public static func paragraphs(_ html: String) -> [String] {
        guard let document = try? SwiftSoup.parseBodyFragment(html), let body = document.body() else { return [] }
        let blocks = ((try? body.select("p,h1,h2,h3,h4,h5,h6,li,pre,blockquote").array()) ?? []).filter { element in
            ((try? element.select("p,li,pre,blockquote").array()) ?? []).allSatisfy { $0 === element }
        }
        let texts = blocks.isEmpty ? [(try? body.text()) ?? ""] : blocks.map { (try? $0.text()) ?? "" }
        return texts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// `paragraphChanges`: paragraphs only the other version has (`removed`) and only
    /// this device's has (`added`), counting repeats.
    public static func changes(local: [String], server: [String]) -> (removed: [String], added: [String]) {
        func unmatched(_ a: [String], _ b: [String]) -> [String] {
            var counts: [String: Int] = [:]
            for line in b { counts[line, default: 0] += 1 }
            return a.filter { line in
                let n = counts[line] ?? 0
                if n > 0 {
                    counts[line] = n - 1
                    return false
                }
                return true
            }
        }
        return (unmatched(server, local), unmatched(local, server))
    }

    public static func wordCount(_ html: String) -> Int {
        paragraphs(html).joined(separator: " ").split(whereSeparator: { $0.isWhitespace }).count
    }
}

/// The conflict screen's words, as the web's `ConflictModal` has them. The lines for a
/// version that will not open are iOS-only: the web refuses to show such a conflict.
public enum ConflictScreenCopy {
    public static let title = "This note changed on two devices"
    public static let header = "Choose which version to keep. You can also keep both."
    public static let deletedHeader = "You edited this note here, but it was deleted on another device."
    public static let thisDevice = "This device"
    public static let otherDevice = "Other device"
    public static let untitled = "Untitled"
    public static let keepThis = "Keep this"
    public static let keeping = "Keeping..."
    public static let restore = "Restore this note"
    public static let restoring = "Restoring..."
    public static let acceptDeletion = "Accept deletion"
    public static let accepting = "Accepting..."
    public static let deletedHeading = "Deleted on another device"
    public static let deletedBody = "Choosing this accepts the deletion and removes the original note from this device."
    public static let keepBoth = "Keep both as separate notes"
    public static let keepCopy = "Keep a copy instead"
    public static let keepBothHelper = "One will be saved as a copy"
    public static let keepCopyHelper = "A copy will be kept here while the deleted original stays gone."
    public static let creatingCopy = "Creating copy…"
    public static let notNow = "Not now"
    public static let paragraphChanges = "Paragraph changes"
    public static let wordsMatch = "The words match; formatting or order may differ."
    public static let otherKept = "The other version will remain as a separate copy."
    public static let otherDevicePrefix = "Other device: "
    public static let thisDevicePrefix = "This device: "
    public static let lockedHeading = "This version could not be opened"
    public static let lockedBody = "It is still encrypted. It will not be saved over, and it will not become an empty copy."
    public static let failed = "This conflict could not be resolved. Nothing was changed. Try again."
    public static let keepLocalLabel = "Keep this device's version"
    public static let keepServerLabel = "Keep other device's version"
    public static let restoreLabel = "Restore local note"
    public static let acceptDeletionLabel = "Accept note deletion"
    public static let keepBothLabel = "Keep both versions as separate notes"
    public static let keepCopyLabel = "Keep a copy instead of the deleted original"

    public static func words(_ count: Int) -> String { "\(count) words" }

    /// The first paragraphs as one plain line, for a version's preview.
    public static func preview(_ html: String) -> String {
        ConflictText.paragraphs(html).joined(separator: " ")
    }
}
