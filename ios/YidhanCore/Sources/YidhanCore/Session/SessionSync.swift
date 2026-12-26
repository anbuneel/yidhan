import Foundation

/// The sync engine's owner, as `AppSession` sees it (milestone 168, session 5).
///
/// `AppSession` lives in `YidhanCore`, which has no store and no network code. The owner
/// lives in `YidhanStore` (`NoteSyncHost`) and is built next to `SessionFactory.makeSession`.
/// The session tells it four things and asks it one:
///
/// - `vaultOpened`: keys are held for this user. Not while locked, and not during a
///   recovery unlock before the new passphrase is saved. After an unlock without a
///   connection the server has not confirmed the keys yet: the notes open, and
///   `RequestGate` holds back every request until it has.
/// - `vaultClosing`: every epoch bump (lock, auto-lock, sign-out, a refused session, a
///   new sign-in or unlock attempt), before the key is wiped. Stops everything now.
/// - `clearLocalData`: after sign-out, a refused session, and at launch with nobody
///   signed in. Deletes every local database, as the web's sign-out does.
/// - `appBecameActive` and `appEnteredBackground`: the scene's phase.
/// - `isOpen` and `localLibrary`: the library from the local store. With no sync open
///   for the user, the session uses the read-only pull, as before.
/// - `seedStarterNotes`: once, when a setup on this device opens the notes.
///
/// Only an account `EditingPermission` allows gets a sync: every signed-in account with
/// the editing switch on, the configured test account with it off. For any other account
/// `vaultOpened` returns false and nothing is built, opened or sent.
@MainActor
public protocol SessionSync: AnyObject {
    /// Starts sync for `userId` with the keys `keyHolder` holds. False when this account
    /// gets no sync: then nothing was built and nothing will be.
    @discardableResult
    func vaultOpened(userId: LowercaseUUID, keyHolder: VaultKeyHolder) -> Bool

    /// Stops the engine, realtime and every trigger, and drops the decrypted state.
    /// Synchronous: nothing of the closing vault runs after it returns.
    func vaultClosing()

    /// Deletes every local database and its sync state. Stops first.
    func clearLocalData()

    func appBecameActive()
    func appEnteredBackground()

    /// Whether a sync is open for `userId`: the library then reads the local store.
    func isOpen(for userId: LowercaseUUID) -> Bool

    /// The library read from the local store, decrypted with `keys`. `refresh` runs a
    /// full sync first (pull to refresh). A failure when no sync is open for `userId`.
    func localLibrary(keys: MasterKey, userId: LowercaseUUID, refresh: Bool) async -> Result<[LibraryNote], LibraryFailure>

    /// Called when the local store changed under the library: a pull, a realtime event,
    /// a local save or a conflict resolve. The session reloads the library.
    var onLocalChange: (@MainActor () -> Void)? { get set }

    /// Called when the server refused the session during a sync. The session goes back
    /// to sign-in.
    var onSessionRefused: (@MainActor () -> Void)? { get set }

    /// Writes a new account's starter notes into the open sync for `userId`, once, right
    /// after setup on this device. False, with nothing written, when no sync is open for
    /// `userId` or the store already holds anything.
    @discardableResult
    func seedStarterNotes(userId: LowercaseUUID, keys: MasterKey) -> Bool

    /// Whether this device writes notes for `userId` (the editing switch). Only for the
    /// wording of setup's last step.
    func writesNotes(for userId: LowercaseUUID) -> Bool

    /// What this phone holds for `userId` that the server does not: read before an
    /// explicit sign-out, which deletes it. Needs no key and decrypts nothing. Reads
    /// only `userId`'s own files. `.unknown` when they cannot be read.
    func unsentWork(for userId: LowercaseUUID) -> UnsentWork
}

extension SessionSync {
    /// An owner that does not say otherwise writes no starter notes.
    @discardableResult
    public func seedStarterNotes(userId: LowercaseUUID, keys: MasterKey) -> Bool { false }

    public func writesNotes(for userId: LowercaseUUID) -> Bool { false }

    /// An owner that keeps no local data holds nothing unsent.
    public func unsentWork(for userId: LowercaseUUID) -> UnsentWork { .nothing }
}
