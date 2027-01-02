import Foundation
import Observation

/// What the account's row says about its recovery key, as of the last read.
public enum RecoveryKeyState: Equatable, Sendable {
    /// Not read yet, or only without a connection: the copy on this phone never says.
    case unknown
    /// The account has no vault this build can wrap a key for yet (a migration to come).
    case notReady
    /// A readable vault with no recovery key.
    case absent
    case present
    /// A damaged recovery wrap or vault, or one from a newer app. Never written over.
    case unreadable

    init(_ account: AccountMetadata) {
        let vault = account.metadata["vault"]
        switch VaultMetadata.read(vault) {
        case .absent:
            self = .notReady
        case .unsupported, .malformed:
            self = .unreadable
        case .valid:
            switch RecoveryWrapMetadata.read(vault?.objectValue?["recoveryWrap"]) {
            case .absent: self = .absent
            case .valid: self = .present
            case .unsupported, .malformed: self = .unreadable
            }
        }
    }
}

/// The library's quiet line for an account with no recovery key
/// (`src/components/RecoveryKeyReminder.tsx`).
public enum RecoveryReminder {
    /// Enough notes to be worth protecting. The two starter notes count.
    public static let noteCount = 5

    /// Only over a readable vault with no wrap at all, never on a build too old to write,
    /// and never again after "Not now".
    public static func isDue(state: RecoveryKeyState, notes: Int, isOutdated: Bool, isDismissed: Bool) -> Bool {
        state == .absent && notes >= noteCount && !isOutdated && !isDismissed
    }
}

/// Making or replacing the recovery key of an open vault, from Settings or the library's
/// reminder (`src/components/RecoveryKeyKit.tsx`). It is shown once, typed back, then saved.
///
/// The key's text lives here only while the screen is up. Every way out (Cancel, a save, a
/// lock, a sign-out) clears it and wipes the kit, and a result that comes later goes nowhere.
@MainActor
@Observable
public final class RecoveryKitModel {
    /// Which screen opened it, so only that one shows it.
    public enum Place: Equatable, Sendable { case settings, library }

    public enum Step: Equatable, Sendable {
        /// Nothing to show. The sheet may still be on its way out.
        case closed
        case preparing
        /// No key could be made. `error` says why.
        case failed
        /// The key, shown.
        case show
        /// The key, typed back.
        case confirm
        case saving
    }

    /// Nil: closed.
    public private(set) var place: Place?
    public private(set) var step: Step = .closed
    /// The key, grouped, while it is shown or checked. Never stored, logged or put in an error.
    public private(set) var recoveryKey: String?
    public private(set) var error: String?
    /// Trying again could make a key. False when only something elsewhere can change that.
    public private(set) var canTryAgain = false
    /// A key was there when this opened, and the new one replaces it.
    public private(set) var replacesKey = false
    /// A key was saved from Settings, since it opened.
    public private(set) var savedKey = false

    @ObservationIgnored weak var session: AppSession?
    /// Internal, for the tests that check it is wiped.
    @ObservationIgnored private(set) var kit: RecoveryKit?
    @ObservationIgnored private var writeSent = false
    /// Moves on every opening and every exit. A result of an older one is dropped.
    @ObservationIgnored private var run = 0

    init() {}

    /// Opens it and makes a key. Replacing one is the reader's choice: only Settings offers
    /// it, and only when it has just said that there is one.
    public func open(from place: Place) async {
        guard self.place == nil, let session, session.screen == .unlocked else { return }
        run += 1
        self.place = place
        savedKey = false
        replacesKey = place == .settings && session.recoveryKeyState == .present
        await prepare()
    }

    public func tryAgain() async {
        guard place != nil, step == .failed, canTryAgain else { return }
        run += 1
        await prepare()
    }

    private func prepare() async {
        guard let session else { return }
        let started = run
        step = .preparing
        error = nil
        do {
            let made = try await session.makeRecoveryKit(replacingExisting: replacesKey)
            guard run == started else { return await made.discard() }
            kit = made
            recoveryKey = made.recoveryKeyText
            step = .show
        } catch {
            guard run == started else { return }
            self.error = RecoveryKitCopy.text(for: error, writeSent: false)
            canTryAgain = RecoveryKitCopy.canTryAgain(after: error)
            step = .failed
        }
    }

    /// "I've saved it".
    public func keySaved() {
        guard step == .show, kit != nil else { return }
        error = nil
        step = .confirm
    }

    public func showAgain() {
        guard step == .confirm else { return }
        error = nil
        step = .show
    }

    /// Saves the key once it is typed back. On failure the same key stays, so a retry sends
    /// it again or finds that it had landed.
    public func save(typed: String) async {
        guard step == .confirm, let session, let kit, let recoveryKey else { return }
        guard RecoveryKey.textsMatch(typed, recoveryKey) else {
            error = SetupCopy.keyNotMatchingYet
            return
        }
        let started = run
        error = nil
        step = .saving
        let outcome = await session.saveRecoveryKit(kit)
        guard run == started else { return }
        if outcome.writeSent { writeSent = true }
        if let failure = outcome.error {
            error = RecoveryKitCopy.text(for: failure, writeSent: writeSent)
            step = .confirm
            return
        }
        let fromSettings = place == .settings
        end()
        savedKey = fromSettings
    }

    /// Cancel, or Done after a failure. Not while a save runs: its key may be the one that
    /// works from here on.
    public func close() {
        guard place != nil, step != .saving else { return }
        let mayHaveSaved = writeSent
        end()
        guard mayHaveSaved, let session else { return }
        Task { await session.refreshRecoveryKeyState() }
    }

    /// Settings closed: "Recovery key saved." has been read.
    public func clearSaved() {
        savedKey = false
    }

    /// Part of every epoch bump.
    func vaultLocked() {
        end()
        savedKey = false
    }

    #if DEBUG
    public static let closedForGallery = RecoveryKitModel()

    /// A fixed state for the debug gallery. Nothing behind it: no kit, no session.
    public static func forGallery(step: Step, recoveryKey: String? = nil, error: String? = nil, replacesKey: Bool = false) -> RecoveryKitModel {
        let model = RecoveryKitModel()
        model.place = .settings
        model.step = step
        model.recoveryKey = recoveryKey
        model.error = error
        model.canTryAgain = true
        model.replacesKey = replacesKey
        return model
    }
    #endif

    private func end() {
        run += 1
        if let kit {
            self.kit = nil
            Task { await kit.discard() }
        }
        recoveryKey = nil
        error = nil
        canTryAgain = false
        replacesKey = false
        writeSent = false
        step = .closed
        place = nil
    }
}

/// The words of the recovery-key screen and its rows, from `RecoveryKeyKit.tsx`,
/// `RecoveryKeySettings.tsx` and `RecoveryKeyReminder.tsx`. Where the web says "reload", the
/// phone says "update". The shown and typed-back steps use `SetupCopy`.
///
/// No line here ever includes the recovery key or a server message.
public enum RecoveryKitCopy {
    public static let title = "Make a recovery key"
    public static let preparing = "Making your recovery key\u{2026}"
    public static let replaces = "The new key replaces your current one once it is saved."
    public static let tryAgain = "Try again"
    public static let cancel = "Cancel"

    // The settings row.
    public static let settingsTitle = "Recovery key"
    public static let make = "Make a recovery key"
    public static let makeNew = "Make a new recovery key"
    public static let saved = "Recovery key saved."
    public static let present = "You have a recovery key. It opens your notes if you forget your passphrase."
    public static let absent = "You don\u{2019}t have a recovery key. Without one, no one can open your notes if you lose your passphrase."
    /// `UNREADABLE_RECOVERY_KEY`.
    public static let unreadable = "Yidhan can\u{2019}t read the recovery key record in your account, so it won\u{2019}t replace it. Your passphrase still opens your notes, so keep it safe. To have the record repaired, write to us at yidhan.vercel.app/support."
    public static let unknown = "Checking for your recovery key needs a connection."
    public static let outdated = "Update Yidhan before making or replacing a recovery key."

    // The library's line.
    public static let reminder = "If you lose your passphrase, only a recovery key can open your notes. You don\u{2019}t have one yet."
    public static let notNow = "Not now"

    // Failures.
    public static let offline = "You\u{2019}re offline. Saving a recovery key needs a connection. Nothing has changed."
    public static let notReady = "A recovery key can\u{2019}t be made just yet. Lock your notes, unlock with your passphrase, then try again."
    public static let exists = "You already have a recovery key, made on another device. You can replace it in Settings, under Recovery key."
    public static let clientOutdated = "Update Yidhan before making a recovery key."
    public static let changed = "Your recovery key or encryption key was changed on another device. Unlock again, then make a new recovery key."
    public static let failed = "The recovery key didn\u{2019}t save. Try again."
    /// A write went out and nothing confirmed it. Either key may be the one that works.
    public static let mayNotHaveSaved = "This recovery key may not have saved. Keep it, and any older one, and try again."

    /// The line under "Recovery key" in Settings.
    public static func status(_ state: RecoveryKeyState, isOutdated: Bool, wasSaved: Bool) -> String {
        if isOutdated { return outdated }
        if wasSaved { return saved }
        switch state {
        case .unknown: return unknown
        case .notReady: return notReady
        case .absent: return absent
        case .present: return present
        case .unreadable: return unreadable
        }
    }

    /// The settings button, or nil where making a key could not work.
    public static func action(_ state: RecoveryKeyState, isOutdated: Bool) -> String? {
        guard !isOutdated else { return nil }
        switch state {
        case .absent: return make
        case .present: return makeNew
        case .unknown, .notReady, .unreadable: return nil
        }
    }

    /// `errorMessage` in `RecoveryKeyKit.tsx`. Never the error's own text.
    static func text(for error: any Error, writeSent: Bool) -> String {
        switch error {
        case VaultProcedureError.notReady, VaultProcedureError.keysDoNotVerify:
            return notReady
        case VaultProcedureError.recoveryKeyExists:
            return exists
        case VaultProcedureError.unreadableStoredValue:
            return unreadable
        case VaultProcedureError.changedElsewhere, VaultProcedureError.accountChanged:
            return changed
        case _ where writeSent, VaultProcedureError.notPersisted:
            return mayNotHaveSaved
        case VaultProcedureError.clientOutdated:
            return clientOutdated
        case AuthGatewayError.network:
            return offline
        default:
            return failed
        }
    }

    static func canTryAgain(after error: any Error) -> Bool {
        switch error {
        case VaultProcedureError.recoveryKeyExists, VaultProcedureError.unreadableStoredValue,
             VaultProcedureError.changedElsewhere, VaultProcedureError.accountChanged,
             VaultProcedureError.notReady, VaultProcedureError.keysDoNotVerify:
            false
        default:
            true
        }
    }
}
