import Foundation
import Observation

/// The "Share as letter" sheet for one note (172-3): read the row, create or replace the
/// letter, stop sharing. The web's `ShareModal`, with these differences:
///
/// - **Only a confirmed note is shared.** The source is the note as saved and confirmed
///   by the server, with its tags, and it must be the version the screen shows. A note
///   with unsynced changes, in the trash, in conflict, locked or another user's gets no
///   new letter. The web saves the open note first and shares what it saved, synced or
///   not.
/// - **Stopping needs no shareable note.** Reading the row and stopping a letter run
///   whenever the session is open, the key is held and the note is this user's, so a
///   live link can always be stopped.
/// - **Read back before the link shows.** After the write, the row is read again and the
///   link is shown only if the row holds this letter's token and ciphertext. A write that
///   the server did not refuse keeps its letter until a read settles it, and the next try
///   reads the row first, so only one key is ever in play.
/// - **Make a new link is one write, over the row this sheet read.** The web stops
///   sharing, then creates; if the create fails, the old link is gone and there is no new
///   one. Here the replace is one update that names the token this sheet read, so a
///   failure leaves the old link working, and a letter another device made since is
///   shown, not overwritten. An insert that finds a row it did not know about does the
///   same.
/// - **Stop sharing names the token.** The revoke matches the row only while it holds the
///   token this sheet read. A letter another device made since is left alone and shown.
/// - **No automatic retry.** A 30-day letter refused by the database cap (`23514`, a
///   clock running ahead) says so in plain words. The user picks a shorter time.
/// - **The expiry of a live letter can change whenever the sheet shows it.** The web
///   offers it only right after it made the link. The request sets `expires_at` and
///   nothing else, only on the row this sheet read, while it is not revoked and not
///   expired. The expiry shown after is the one in the server's reply. Like Stop
///   sharing, it needs no shareable note. It is not offered offline.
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
        /// The row may not be read: no session, no key, or not this user's note.
        /// Nothing was sent.
        case refused(LetterRefusal)
        /// The row could not be read.
        case loadFailed(LetterProblem)
        /// The row is read; `row` and `link` say what there is. `createRefusal` says
        /// whether a new letter may be made.
        case ready
        case creating
        case revoking
        /// A live letter's expiry is changing.
        case changingExpiry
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
    /// Why a new letter may not be made now. Nil when it may. Stopping a live letter
    /// does not depend on it.
    public private(set) var createRefusal: LetterRefusal?
    /// The expiry the next letter gets.
    public var expiry: LetterExpiry = .standard
    /// Whether the next link carries the title's slug. Off by default, as on the web.
    public var includesTitle = false

    /// Counts, for tests.
    public private(set) var createsStarted = 0
    public private(set) var revokesStarted = 0
    public private(set) var expiryChangesStarted = 0

    @ObservationIgnored private let server: any LetterServer
    @ObservationIgnored private let origin: LetterOrigin
    @ObservationIgnored private let source: @MainActor () -> LetterSourceRead
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let networkOffline: @MainActor () -> Bool
    @ObservationIgnored private let clientVersionGate: ClientVersionGate?
    @ObservationIgnored private let recheckClientVersion: (@Sendable () async -> ClientVersionStatus)?
    @ObservationIgnored private let makeLetter: (LetterPayload) throws -> NewLetter
    @ObservationIgnored private var keyObservation: KeyClearObservation?
    /// Bumped by every close. A reply that arrives after one changes nothing.
    @ObservationIgnored private var epoch = 0
    /// A letter whose write was sent and whose outcome is unknown. The next try reads
    /// the row first and shows this letter's link if the row holds it.
    @ObservationIgnored private var pending: Pending?
    /// The token the shown link opens.
    @ObservationIgnored private var linkToken: String?
    /// Bumped by every load, create and revoke. A load's reply applies only while it is
    /// still the latest thing this sheet started.
    @ObservationIgnored private var loadSequence = 0
    @ObservationIgnored private var loadInFlight = false

    private final class Pending {
        let letter: NewLetter
        let write: LetterWrite
        let expiry: LetterExpiry
        let contentHash: String
        let tags: [LetterTag]
        var sent = false

        init(letter: NewLetter, write: LetterWrite, expiry: LetterExpiry, source: LetterSource) {
            self.letter = letter
            self.write = write
            self.expiry = expiry
            contentHash = source.contentHash
            tags = source.tags
        }

        /// The same letter would be made from `source` now.
        func matches(_ source: LetterSource, expiry wanted: LetterExpiry) -> Bool {
            expiry == wanted && contentHash == source.contentHash && tags == source.tags && !letter.key.isWiped
        }
    }

    /// - Parameters:
    ///   - source: reads the note as saved and confirmed, or why it may not be shared.
    ///   - keyHolder: lock, auto-lock and sign-out close the sheet before the key clears.
    ///   - isOffline: the device has no network. The expiry control is then disabled.
    ///   - makeLetter: a fresh key, token and IV from the system's random source. Tests
    ///     pass their own only to check what happens around it.
    public init(
        noteId: LowercaseUUID,
        server: any LetterServer,
        origin: LetterOrigin,
        source: @escaping @MainActor () -> LetterSourceRead,
        keyHolder: VaultKeyHolder?,
        now: @escaping () -> Date = Date.init,
        isOffline: @escaping @MainActor () -> Bool = { false },
        clientVersionGate: ClientVersionGate? = nil,
        recheckClientVersion: (@Sendable () async -> ClientVersionStatus)? = nil,
        makeLetter: @escaping (LetterPayload) throws -> NewLetter = { try LetterCipher.create($0) }
    ) {
        self.noteId = noteId
        self.server = server
        self.origin = origin
        self.source = source
        self.now = now
        networkOffline = isOffline
        self.clientVersionGate = clientVersionGate
        self.recheckClientVersion = recheckClientVersion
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

    public var isBusy: Bool { phase == .loading || phase == .creating || phase == .revoking || phase == .changingExpiry }

    /// The device has no network.
    public var isOffline: Bool { networkOffline() }

    /// Whether this build is confirmed older than `min_ios_version`.
    public var isClientOutdated: Bool { clientVersionGate?.blocksSends == true }

    /// Whether the live letter's expiry may be changed now: the sheet is idle, the row
    /// it read is live, the device is online, this build is not outdated, and no new
    /// letter's outcome is unknown.
    public var mayChangeExpiry: Bool {
        phase == .ready && state().isLive && !isOffline && !createOutcomeUnknown && !isClientOutdated
    }

    private func effectiveCreateRefusal(from read: LetterSourceRead) -> LetterRefusal? {
        if let refusal = read.refusal, refusal.blocksReading { return refusal }
        if isClientOutdated { return .clientOutdated }
        return read.refusal
    }

    /// A create or replace was sent and its reply lost. Its letter may or may not be the
    /// row now; only the create's retry settles that. Until it does, no expiry change
    /// runs: it could name a token that is no longer there, or leave the held key behind.
    private var createOutcomeUnknown: Bool { pending?.sent ?? false }
    public var isClosed: Bool { phase == .closed }

    // MARK: Reading

    /// Reads the row, unless the session, key or note owner rule out even that: then
    /// nothing is sent. A note that may not get a new letter is still read, so its live
    /// letter can be stopped. A second call while one runs does nothing.
    public func load() async {
        guard phase != .closed, phase != .creating, phase != .revoking, phase != .changingExpiry, !loadInFlight else { return }
        let read = source()
        createRefusal = effectiveCreateRefusal(from: read)
        if let refusal = read.refusal, refusal.blocksReading {
            phase = .refused(refusal)
            return
        }
        phase = .loading
        loadInFlight = true
        loadSequence += 1
        let started = epoch, sequence = loadSequence
        do {
            let current = try await server.letter(noteId: noteId)
            guard started == epoch, sequence == loadSequence else { return }
            loadInFlight = false
            adopt(current)
            showExpiryOfRow()
            phase = .ready
        } catch {
            guard started == epoch, sequence == loadSequence else { return }
            loadInFlight = false
            phase = .loadFailed(LetterProblem(error, action: .load))
        }
    }

    /// The store changed under the sheet: a sheet that could not read loads once it
    /// may; a ready sheet updates whether a new letter may be made. A link already
    /// shown stays.
    public func sourceChanged() async {
        switch phase {
        case .refused:
            await load()
        case .ready:
            let read = source()
            if let refusal = read.refusal, refusal.blocksReading {
                phase = .refused(refusal)
            }
            createRefusal = effectiveCreateRefusal(from: read)
        default:
            return
        }
    }

    /// Any load still running is stale once a write starts.
    private func endLoads() {
        loadSequence += 1
        loadInFlight = false
    }

    // MARK: Creating

    /// Makes a letter, or replaces the one there is: one write, then a read-back. A
    /// second call while one runs does nothing.
    public func create() async {
        guard phase == .ready else { return }
        if isClientOutdated {
            createRefusal = .clientOutdated
            return
        }
        let read = source()
        guard case .ready(let note) = read else {
            if let refusal = read.refusal {
                createRefusal = refusal
                if refusal.blocksReading { phase = .refused(refusal) }
            }
            return
        }
        createRefusal = nil
        let expiry = self.expiry
        let wasLive = state().isLive
        // The write goes over the row this sheet read and shows, and nothing else.
        var base = row
        problem = nil
        notice = nil
        endLoads()
        phase = .creating
        let started = epoch
        if let recheckClientVersion {
            let status = await recheckClientVersion()
            guard started == epoch else { return }
            if ClientVersionGuard.blocksSends(status) || isClientOutdated {
                createRefusal = .clientOutdated
                phase = .ready
                return
            }
        }
        createsStarted += 1

        // A letter whose write was sent and never confirmed. The row may hold it. Until
        // that is known it keeps its key: this sheet has the only one.
        var stored: LetterRow?
        if let last = pending, last.sent {
            do {
                let current = try await server.letter(noteId: noteId)
                guard started == epoch else { return }
                if let current, current.holds(last.write, noteId: noteId) { stored = current }
            } catch {
                guard started == epoch else { return }
                problem = LetterProblem(error as? LetterFailure ?? .server, action: .create)
                phase = .ready
                return
            }
        }

        let attempt: Pending
        if let pending, pending.matches(note, expiry: expiry) {
            attempt = pending
        } else {
            // Another letter is wanted now. It goes over the last one, if that landed.
            if let landed = stored {
                base = landed
                row = landed
                stored = nil
            }
            dropPending()
            do {
                let sharedAt = now()
                let letter = try makeLetter(LetterPayload(title: note.title, content: note.content, tags: note.tags, sharedAt: sharedAt))
                let write = LetterWrite(token: letter.token, encrypted: letter.encrypted, expiresAt: expiry.expiresAt(from: sharedAt))
                attempt = Pending(letter: letter, write: write, expiry: expiry, source: note)
                pending = attempt
            } catch {
                problem = .couldNotCreate
                phase = .ready
                return
            }
        }

        do {
            if stored == nil {
                attempt.sent = true
                do {
                    try await write(attempt.write, over: base)
                } catch {
                    guard started == epoch else { return }
                    // The server said no: this letter is not stored. Any other answer
                    // leaves that open, and the key stays for the retry.
                    if (error as? LetterFailure)?.mayHaveLanded == false { dropPending() }
                    throw error
                }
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
        } catch LetterFailure.alreadyExists, LetterFailure.rowChanged {
            // The row is not the one this sheet read: another device made or replaced a
            // letter since. Show it; overwrite nothing.
            guard started == epoch else { return }
            dropPending()
            do {
                let current = try await server.letter(noteId: noteId)
                guard started == epoch else { return }
                adopt(current)
            } catch {
                guard started == epoch else { return }
            }
            problem = .changedElsewhere
            phase = .ready
        } catch {
            guard started == epoch else { return }
            // A read-back that failed says nothing about the write before it, so the key
            // stays. A write the server refused dropped it above.
            let failure = error as? LetterFailure ?? .server
            problem = (failure == .expiryTooLong && expiry == .thirtyDays) ? .clockAhead : LetterProblem(failure, action: .create)
            phase = .ready
        }
    }

    /// `createNoteShare`'s write, over the row this sheet read: replace it while it
    /// still holds the token read, or insert when there was none. Either way a row
    /// another device wrote since fails the write (`rowChanged`, `alreadyExists`).
    private func write(_ write: LetterWrite, over base: LetterRow?) async throws {
        if let base {
            _ = try await server.replaceLetter(id: base.id, token: base.token, write)
        } else {
            _ = try await server.insertLetter(noteId: noteId, write)
        }
    }

    // MARK: Stopping

    /// Stops the live letter this sheet read. The row is read back after, and shown as
    /// it is: revoked, or another device's newer letter, which is left alone.
    public func revoke() async {
        guard phase == .ready, let current = row, current.state(now: now()).isLive else { return }
        // Stopping needs no note content: only the session, the key and the owner.
        if let refusal = source().refusal, refusal.blocksReading {
            phase = .refused(refusal)
            return
        }
        problem = nil
        notice = nil
        endLoads()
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

    // MARK: Changing the expiry

    /// Sets a new expiry on the live letter this sheet read
    /// (`updateNoteShareExpiration`). Only `expires_at` changes: the link, its key and
    /// the stored letter stay, and the note is not touched. The row shown after is the
    /// server's reply. A second call while one runs does nothing, as does a call
    /// offline, on a letter that is not live, or while a new letter's outcome is unknown.
    /// The retry message from that create stays on screen.
    public func changeExpiry(to wanted: LetterExpiry) async {
        guard phase == .ready, !createOutcomeUnknown, let current = row, case .live(let ends) = current.state(now: now()) else { return }
        if isClientOutdated {
            createRefusal = .clientOutdated
            return
        }
        guard !isOffline else {
            problem = .offline
            return
        }
        // Like stopping, this needs no note content: only the session, the key and the
        // owner.
        if let refusal = source().refusal, refusal.blocksReading {
            // The refused sheet shows no link, so no notice about one.
            notice = nil
            phase = .refused(refusal)
            return
        }
        let before = LetterExpiry.covering(ends, now: now())
        problem = nil
        endLoads()
        phase = .changingExpiry
        let started = epoch
        if let recheckClientVersion {
            let status = await recheckClientVersion()
            guard started == epoch else { return }
            if ClientVersionGuard.blocksSends(status) || isClientOutdated {
                createRefusal = .clientOutdated
                phase = .ready
                return
            }
        }
        expiryChangesStarted += 1
        expiry = wanted
        do {
            let stored = try await server.changeLetterExpiry(noteId: noteId, token: current.token, LetterExpiryChange(wanted, now: now()))
            guard started == epoch else { return }
            adopt(stored)
            if !stored.isSameLetter(as: current) || stored.revokedAt != nil {
                problem = .changedElsewhere
                showExpiryOfRow()
            }
            // Otherwise the picker keeps the choice: the row now ends `wanted` days from
            // the time sent.
        } catch {
            guard started == epoch else { return }
            let failure = error as? LetterFailure ?? .server
            switch failure {
            case .offline, .cancelled, .sessionEnded, .notAllowed:
                // The outcome is unknown or nothing was sent. The row shown stays.
                problem = LetterProblem(failure, action: .changeExpiry)
            default:
                // The server answered no. Read the row, so the sheet shows the truth:
                // stopped or expired on another device, or replaced.
                var replaced = false
                do {
                    let back = try await server.letter(noteId: noteId)
                    guard started == epoch else { return }
                    adopt(back)
                    replaced = back != nil && back?.token != current.token
                } catch {
                    guard started == epoch else { return }
                }
                if replaced {
                    problem = .changedElsewhere
                } else if failure == .expiryTooLong && wanted == .thirtyDays {
                    problem = .clockAheadExpiry
                } else {
                    problem = .couldNotChangeExpiry
                }
            }
            expiry = before
            showExpiryOfRow()
        }
        phase = .ready
    }

    /// The picker shows the choice that covers the live row's days left.
    private func showExpiryOfRow() {
        if case .live(let ends) = state() { expiry = .covering(ends, now: now()) }
    }

    // MARK: Closing

    /// The sheet closed, or the vault is locking. The key is wiped, the link dropped,
    /// and any reply still on its way changes nothing.
    public func close() {
        epoch += 1
        endLoads()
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

    /// Takes a freshly read row. The shown link goes when the row no longer opens it,
    /// and the notice about that link goes with it.
    private func adopt(_ read: LetterRow?) {
        row = read
        if let linkToken, read?.token != linkToken || read?.revokedAt != nil || !(read?.state(now: now()).isLive ?? false) {
            self.linkToken = nil
            link = nil
            notice = nil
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
    /// The live letter's expiry did not change.
    case couldNotChangeExpiry
    /// A change to 30 days was refused by the 30-day cap: the phone's clock is ahead.
    case clockAheadExpiry
    /// Another device changed the letter while this one worked.
    case changedElsewhere

    enum Action { case load, create, revoke, changeExpiry }

    init(_ error: any Error, action: Action) {
        switch error as? LetterFailure {
        case .offline?: self = .offline
        case .sessionEnded?, .notAllowed?: self = .sessionEnded
        default:
            switch action {
            case .load: self = .couldNotLoad
            case .create: self = .couldNotCreate
            case .revoke: self = .couldNotRevoke
            case .changeExpiry: self = .couldNotChangeExpiry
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
