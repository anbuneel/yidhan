import Foundation
import Observation

/// The "Share as letter" sheet for one note (172-3): read the row, create or replace the
/// letter, stop sharing. The web's `ShareModal`, with these differences:
///
/// - **Only a confirmed note is shared.** The source is the note as saved and confirmed
///   by the server, with its tags. A note with unsynced changes, in the trash, in
///   conflict, locked or another user's is refused before any request. The web saves the
///   open note first and shares what it saved, synced or not.
/// - **Read back before the link shows.** After the write, the row is read again and the
///   link is shown only if the row holds this letter's token and ciphertext. A write whose
///   reply was lost keeps its letter, and the next try reads the row first, so only one
///   key is ever in play.
/// - **Make a new link is one write.** The web stops sharing, then creates; if the create
///   fails, the old link is gone and there is no new one. Here the replace is one update,
///   so a failure leaves the old link working.
/// - **Stop sharing names the token.** The revoke matches the row only while it holds the
///   token this sheet read. A letter another device made since is left alone and shown.
/// - **No automatic retry.** A 30-day letter refused by the database cap (`23514`, a
///   clock running ahead) says so in plain words. The user picks a shorter time.
///
/// The key and the link live only here, in memory. The key is wiped as soon as the link
/// is built, and the link is dropped when the sheet closes, the vault locks or the user
/// signs out. Nothing of either is stored, logged or put in an error. Like the web, a
/// link cannot be shown again later: to get one, make a new link.
@MainActor
@Observable
public final class LetterSheetModel {
    public enum Phase: Equatable, Sendable {
        /// Reading the row.
        case loading
        /// The note may not be shared now. Nothing was sent.
        case refused(LetterRefusal)
        /// The row could not be read.
        case loadFailed(LetterProblem)
        /// The row is read; `row` and `link` say what there is.
        case ready
        case creating
        case revoking
        /// The sheet closed, or the vault locked. Nothing more is sent or shown.
        case closed
    }

    public let noteId: LowercaseUUID
    public private(set) var phase: Phase = .loading
    /// The note's row, as last read. Nil when there is none.
    public private(set) var row: LetterRow?
    /// The full link, only right after this sheet made it and read it back.
    public private(set) var link: String?
    /// What went wrong with the last action, in words the sheet shows.
    public private(set) var problem: LetterProblem?
    /// What the last action did.
    public private(set) var notice: LetterNotice?
    /// The expiry the next letter gets.
    public var expiry: LetterExpiry = .standard
    /// Whether the next link carries the title's slug. Off by default, as on the web.
    public var includesTitle = false

    /// Counts, for tests.
    public private(set) var createsStarted = 0
    public private(set) var revokesStarted = 0

    @ObservationIgnored private let server: any LetterServer
    @ObservationIgnored private let origin: LetterOrigin
    @ObservationIgnored private let source: @MainActor () -> LetterSourceRead
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let makeLetter: (LetterPayload) throws -> NewLetter
    @ObservationIgnored private var keyObservation: KeyClearObservation?
    /// Bumped by every close. A reply that arrives after one changes nothing.
    @ObservationIgnored private var epoch = 0
    /// A letter whose write was sent and whose outcome is unknown. The next try reads
    /// the row first and shows this letter's link if the row holds it.
    @ObservationIgnored private var pending: Pending?
    /// The token the shown link opens.
    @ObservationIgnored private var linkToken: String?

    private final class Pending {
        let letter: NewLetter
        let write: LetterWrite
        let expiry: LetterExpiry
        let contentHash: String
        var sent = false

        init(letter: NewLetter, write: LetterWrite, expiry: LetterExpiry, contentHash: String) {
            self.letter = letter
            self.write = write
            self.expiry = expiry
            self.contentHash = contentHash
        }
    }

    /// - Parameters:
    ///   - source: reads the note as saved and confirmed, or why it may not be shared.
    ///   - keyHolder: lock, auto-lock and sign-out close the sheet before the key clears.
    ///   - makeLetter: a fresh key, token and IV from the system's random source. Tests
    ///     pass their own only to check what happens around it.
    public init(
        noteId: LowercaseUUID,
        server: any LetterServer,
        origin: LetterOrigin,
        source: @escaping @MainActor () -> LetterSourceRead,
        keyHolder: VaultKeyHolder?,
        now: @escaping () -> Date = Date.init,
        makeLetter: @escaping (LetterPayload) throws -> NewLetter = { try LetterCipher.create($0) }
    ) {
        self.noteId = noteId
        self.server = server
        self.origin = origin
        self.source = source
        self.now = now
        self.makeLetter = makeLetter
        keyObservation = keyHolder?.observeWillClear { [weak self] in self?.close() }
        if keyHolder != nil, keyHolder?.keys == nil { close() }
    }

    /// The state the sheet shows, from the row alone.
    public func state(at date: Date? = nil) -> LetterState {
        LetterState(row: row, now: date ?? now())
    }

    /// For tests: a letter key is still held, unwiped.
    public var holdsKey: Bool { pending.map { !$0.letter.key.isWiped } ?? false }

    public var isBusy: Bool { phase == .loading || phase == .creating || phase == .revoking }
    public var isClosed: Bool { phase == .closed }

    // MARK: Reading

    /// Reads the row, unless the note may not be shared: then nothing is sent.
    public func load() async {
        guard phase != .closed, phase != .creating, phase != .revoking else { return }
        if case .refused(let refusal) = source() {
            phase = .refused(refusal)
            return
        }
        phase = .loading
        let started = epoch
        do {
            let read = try await server.letter(noteId: noteId)
            guard started == epoch else { return }
            adopt(read)
            if case .live(let ends) = state() { expiry = .covering(ends, now: now()) }
            phase = .ready
        } catch {
            guard started == epoch else { return }
            phase = .loadFailed(LetterProblem(error, action: .load))
        }
    }

    /// The store changed under the sheet: a refused note that is now shareable loads its
    /// row; a ready note that is no longer shareable is refused. A link already shown
    /// stays.
    public func sourceChanged() async {
        switch phase {
        case .refused:
            await load()
        case .ready:
            if case .refused(let refusal) = source() { phase = .refused(refusal) }
        default:
            return
        }
    }

    // MARK: Creating

    /// Makes a letter, or replaces the one there is: one write, then a read-back. A
    /// second call while one runs does nothing.
    public func create() async {
        guard phase == .ready else { return }
        guard case .ready(let note) = source() else {
            if case .refused(let refusal) = source() { phase = .refused(refusal) }
            return
        }
        let expiry = self.expiry
        let wasLive = state().isLive
        problem = nil
        notice = nil
        phase = .creating
        createsStarted += 1
        let started = epoch

        let attempt: Pending
        if let pending, pending.expiry == expiry, pending.contentHash == note.contentHash, !pending.letter.key.isWiped {
            attempt = pending
        } else {
            dropPending()
            do {
                let sharedAt = now()
                let letter = try makeLetter(LetterPayload(title: note.title, content: note.content, tags: note.tags, sharedAt: sharedAt))
                let write = LetterWrite(token: letter.token, encrypted: letter.encrypted, expiresAt: expiry.expiresAt(from: sharedAt))
                attempt = Pending(letter: letter, write: write, expiry: expiry, contentHash: note.contentHash)
                pending = attempt
            } catch {
                problem = .couldNotCreate
                phase = .ready
                return
            }
        }

        do {
            var stored: LetterRow?
            if attempt.sent {
                // The last try's reply was lost. The row may hold its letter already.
                let current = try await server.letter(noteId: noteId)
                guard started == epoch else { return }
                if let current, current.holds(attempt.write, noteId: noteId) { stored = current }
            }
            if stored == nil {
                attempt.sent = true
                try await write(attempt.write, started: started)
                guard started == epoch else { return }
                let back = try await server.letter(noteId: noteId)
                guard started == epoch else { return }
                guard let back, back.holds(attempt.write, noteId: noteId) else {
                    // Another device wrote the row after this write. Its letter is the one
                    // that opens; this one's key is useless.
                    dropPending()
                    adopt(back)
                    problem = .changedElsewhere
                    phase = .ready
                    return
                }
                stored = back
            }
            let url = try LetterLink.url(
                origin: origin.value,
                token: attempt.letter.token,
                key: attempt.letter.key,
                slugTitle: includesTitle ? note.title : nil
            )
            dropPending()
            row = stored
            link = url
            linkToken = attempt.write.token.value
            notice = wasLive ? .replaced : .created
            phase = .ready
        } catch {
            guard started == epoch else { return }
            let failure = error as? LetterFailure ?? .server
            // Only a reply that never came leaves the outcome unknown. Every other
            // answer means this letter is not stored, or not worth retrying as it is.
            if failure != .offline && failure != .cancelled { dropPending() }
            problem = (failure == .expiryTooLong && expiry == .thirtyDays) ? .clockAhead : LetterProblem(failure, action: .create)
            phase = .ready
        }
    }

    /// `createNoteShare`'s write: replace the note's row if it has one, otherwise insert;
    /// an insert that loses a race to another device becomes a replace.
    private func write(_ write: LetterWrite, started: Int) async throws {
        if let id = try await server.letterId(noteId: noteId) {
            guard started == epoch else { throw LetterFailure.cancelled }
            _ = try await server.replaceLetter(id: id, write)
            return
        }
        guard started == epoch else { throw LetterFailure.cancelled }
        do {
            _ = try await server.insertLetter(noteId: noteId, write)
        } catch LetterFailure.alreadyExists {
            guard started == epoch else { throw LetterFailure.cancelled }
            guard let id = try await server.letterId(noteId: noteId) else { throw LetterFailure.server }
            guard started == epoch else { throw LetterFailure.cancelled }
            _ = try await server.replaceLetter(id: id, write)
        }
    }

    // MARK: Stopping

    /// Stops the live letter this sheet read. The row is read back after, and shown as
    /// it is: revoked, or another device's newer letter, which is left alone.
    public func revoke() async {
        guard phase == .ready, let current = row, current.state(now: now()).isLive else { return }
        guard case .ready = source() else {
            if case .refused(let refusal) = source() { phase = .refused(refusal) }
            return
        }
        problem = nil
        notice = nil
        phase = .revoking
        revokesStarted += 1
        let started = epoch
        do {
            try await server.revokeLetter(noteId: noteId, token: current.token, at: VaultTime.isoString(now()))
            guard started == epoch else { return }
            let back = try await server.letter(noteId: noteId)
            guard started == epoch else { return }
            adopt(back)
            if let back, back.token == current.token, back.revokedAt != nil {
                notice = .stopped
            } else if let back, back.token != current.token {
                problem = .changedElsewhere
            } else if back == nil {
                notice = .stopped
            } else {
                problem = .couldNotRevoke
            }
            phase = .ready
        } catch {
            guard started == epoch else { return }
            problem = LetterProblem(error as? LetterFailure ?? .server, action: .revoke)
            phase = .ready
        }
    }

    // MARK: Closing

    /// The sheet closed, or the vault is locking. The key is wiped, the link dropped,
    /// and any reply still on its way changes nothing.
    public func close() {
        epoch += 1
        dropPending()
        link = nil
        linkToken = nil
        row = nil
        problem = nil
        notice = nil
        phase = .closed
        keyObservation?.cancel()
        keyObservation = nil
    }

    // MARK: Helpers

    private func dropPending() {
        pending?.letter.key.wipe()
        pending = nil
    }

    /// Takes a freshly read row. The shown link goes when the row no longer opens it.
    private func adopt(_ read: LetterRow?) {
        row = read
        if let linkToken, read?.token != linkToken || read?.revokedAt != nil || !(read?.state(now: now()).isLive ?? false) {
            self.linkToken = nil
            link = nil
        }
    }
}

/// What went wrong, in words the sheet shows. None carries the server's text.
public enum LetterProblem: Equatable, Sendable {
    case offline
    case sessionEnded
    case couldNotLoad
    case couldNotCreate
    case couldNotRevoke
    /// A 30-day letter was refused by the 30-day cap: the phone's clock is ahead.
    case clockAhead
    /// Another device changed the letter while this one worked.
    case changedElsewhere

    enum Action { case load, create, revoke }

    init(_ error: any Error, action: Action) {
        switch error as? LetterFailure {
        case .offline?: self = .offline
        case .sessionEnded?, .notAllowed?: self = .sessionEnded
        default:
            switch action {
            case .load: self = .couldNotLoad
            case .create: self = .couldNotCreate
            case .revoke: self = .couldNotRevoke
            }
        }
    }
}

public enum LetterNotice: Equatable, Sendable {
    case created
    /// A new link replaced a live one. The old link no longer opens.
    case replaced
    case stopped
}
