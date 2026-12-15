import Foundation

/// Face ID unlock (item 106): the setting, the Keychain item and the rules that decide
/// whether a key read back may unlock. `AppSession` calls it; it never holds a key.
///
/// The setting is per account, in `UserDefaults` under `yidhan-<userId>-biometric-unlock`,
/// off by default, like the web's `yidhan-<userId>-vault-remember-browser`. Its value is
/// the biometric set when it was turned on, so a later change of faces or fingers is
/// noticed even when no item exists. It holds no key.
///
/// With the setting on, the item is written in two places only: turning the setting on
/// from an unlocked session, and after a passphrase unlock (as the web re-saves a
/// remembered key on every unlock). Both first verify the key against a fresh read of
/// the account. With it off, nothing is written to the Keychain at all.
@MainActor
public final class BiometricUnlock {
    let keychain: any BiometricKeychain
    let defaults: UserDefaults

    /// Set on the first launch after an install. An uninstall clears `UserDefaults` but
    /// not the Keychain, so its absence means any item left is from an earlier install.
    nonisolated static let installMarkerKey = "yidhan-biometric-install-marker"

    nonisolated static func settingKey(for userId: LowercaseUUID) -> String {
        "yidhan-\(userId.value)-biometric-unlock"
    }

    /// Set when a delete of every item failed (sign-out, the install sweep). While set,
    /// nothing is offered, and the delete is tried again at each attach and offer.
    nonisolated static let pendingSweepKey = "yidhan-biometric-pending-sweep"

    /// Set when deleting one user's item failed (a stale item, a re-wrap).
    /// While set, that user is offered nothing, and the delete is tried again.
    nonisolated static func pendingDeleteKey(for userId: LowercaseUUID) -> String {
        "yidhan-\(userId.value)-biometric-pending-delete"
    }

    /// Set once the reader answered "Use Face ID next time?" for this account, either
    /// way. It is never asked again on this device.
    nonisolated static func invitedKey(for userId: LowercaseUUID) -> String {
        "yidhan-\(userId.value)-biometric-invited"
    }

    init(keychain: any BiometricKeychain, defaults: UserDefaults) {
        self.keychain = keychain
        self.defaults = defaults
    }

    #if os(iOS)
    /// The real Keychain and `UserDefaults.standard`.
    public static func system(defaults: UserDefaults = .standard) -> BiometricUnlock {
        BiometricUnlock(keychain: SystemBiometricKeychain(), defaults: defaults)
    }
    #endif

    // MARK: Install

    /// On the first launch after an install, deletes every item. Runs before anything
    /// else reads the Keychain. The marker is set only after the delete succeeded, so a
    /// failed sweep runs again at the next launch. Also retries a failed sign-out delete.
    func sweepAfterInstall() {
        if !defaults.bool(forKey: Self.installMarkerKey) {
            guard keychain.deleteAll() else { return }
            defaults.set(true, forKey: Self.installMarkerKey)
            defaults.removeObject(forKey: Self.pendingSweepKey)
        }
        retryPendingSweep()
    }

    /// Tries a failed delete-all again. True when nothing is pending.
    @discardableResult
    private func retryPendingSweep() -> Bool {
        guard defaults.bool(forKey: Self.pendingSweepKey) else { return true }
        guard keychain.deleteAll() else { return false }
        defaults.removeObject(forKey: Self.pendingSweepKey)
        return true
    }

    /// Tries a failed delete of one user's item again. True when nothing is pending.
    @discardableResult
    private func retryPendingDelete(for userId: LowercaseUUID) -> Bool {
        guard defaults.bool(forKey: Self.pendingDeleteKey(for: userId)) else { return true }
        guard keychain.delete(for: userId) else { return false }
        defaults.removeObject(forKey: Self.pendingDeleteKey(for: userId))
        return true
    }

    // MARK: The setting

    public var availability: BiometricAvailability { keychain.availability() }

    /// The kind to name in labels: the device's own, or Face ID when it cannot say.
    public var kind: BiometricKind { availability.kind ?? .faceID }

    public func isOn(for userId: LowercaseUUID) -> Bool {
        defaults.data(forKey: Self.settingKey(for: userId)) != nil
    }

    private func turnOn(for userId: LowercaseUUID, state: Data?) {
        defaults.set(state ?? Data(), forKey: Self.settingKey(for: userId))
    }

    /// True when a passphrase unlock may ask, once, to turn the setting on: the device
    /// can use Face ID now, the setting is off, this account was never asked here, and
    /// no failed delete is waiting. Reads no item and shows no prompt.
    func mayInvite(for userId: LowercaseUUID) -> Bool {
        guard case .available = keychain.availability() else { return false }
        return !isOn(for: userId)
            && !defaults.bool(forKey: Self.invitedKey(for: userId))
            && !defaults.bool(forKey: Self.pendingSweepKey)
            && !defaults.bool(forKey: Self.pendingDeleteKey(for: userId))
    }

    func markInvited(for userId: LowercaseUUID) {
        defaults.set(true, forKey: Self.invitedKey(for: userId))
    }

    /// Turns the setting off and deletes the item. A failed delete is tried again at
    /// the next offer: with the setting off, any item left is deleted there.
    func turnOff(for userId: LowercaseUUID) {
        defaults.removeObject(forKey: Self.settingKey(for: userId))
        deleteItem(for: userId)
    }

    /// True when the faces or fingers differ from those set up when the setting was
    /// turned on. False when either side cannot say.
    func biometricSetChanged(for userId: LowercaseUUID) -> Bool {
        guard
            let enrolled = defaults.data(forKey: Self.settingKey(for: userId)), !enrolled.isEmpty,
            let now = keychain.biometricState()
        else { return false }
        return enrolled != now
    }

    // MARK: The locked screen

    enum Offer: Equatable {
        case none
        case offer(BiometricKind)
        /// The biometric set changed. The setting was turned off and the item deleted.
        case changed(BiometricKind)
    }

    /// What the unlock screen offers this user. Knows only whether an item exists: no
    /// prompt, and no attributes (a device does not return them before the prompt).
    /// Retries any delete that failed before, and offers nothing until it succeeds.
    func offer(for userId: LowercaseUUID) -> Offer {
        guard retryPendingSweep(), retryPendingDelete(for: userId) else { return .none }
        guard isOn(for: userId) else {
            // Off: an item left by a failed delete is deleted now. Nothing is written.
            if keychain.hasItem(for: userId) { deleteItem(for: userId) }
            return .none
        }
        // The face set first, so a changed or empty set turns the setting off even when
        // there is no item (one iOS removed).
        let availability = keychain.availability()
        if case .notEnrolled(let kind) = availability {
            // Every face or finger was removed: a `.biometryCurrentSet` item no longer opens.
            turnOff(for: userId)
            return .changed(kind)
        }
        if biometricSetChanged(for: userId) {
            turnOff(for: userId)
            return .changed(availability.kind ?? .faceID)
        }
        // The item is looked up by this user's id. Whose key it holds is checked after
        // the prompt, in `decide`, with the attributes the read returns.
        guard keychain.hasItem(for: userId) else { return .none }
        switch availability {
        case .available(let kind):
            return .offer(kind)
        case .notEnrolled, .lockedOut, .noPasscode, .notAvailable:
            return .none
        }
    }

    // MARK: Storing

    enum StoreOutcome: Equatable {
        case stored
        /// No valid vault, so no `keyCheckVersion`: an unmigrated account.
        case needsMigration
        case keyCheckFailed
        case keychainFailed
        /// The biometric set changed since the setting was turned on. Turned off.
        case biometricSetChanged
    }

    /// Stores `keys` for `userId`, with the vault's `keyCheckVersion` and key check, only
    /// if the key check in `account` (read fresh just before) verifies with them.
    func store(_ keys: MasterKey, for userId: LowercaseUUID, account: AccountMetadata) -> StoreOutcome {
        guard account.userId == userId else { return .keyCheckFailed }
        guard case .valid(let vault) = VaultMetadata.read(account.metadata["vault"]) else { return .needsMigration }
        let check = StoredKeyCheck.select(from: account.metadata)
        guard check.source == .vault, check.verifies(keys, userId: userId) else { return .keyCheckFailed }
        let info = BiometricItemInfo(
            format: BiometricItemInfo.currentFormat,
            userId: userId.value,
            keyCheckVersion: vault.keyCheckVersion,
            keyCheck: vault.keyCheck,
            keyCheckIv: vault.keyCheckIv
        )
        do {
            try keychain.store(keys, info: info, for: userId)
        } catch {
            return .keychainFailed
        }
        return .stored
    }

    /// Turning the setting on, after the prompt passed and a fresh read: stores the item
    /// and turns the setting on only if the store succeeded.
    func enrol(_ keys: MasterKey, for userId: LowercaseUUID, account: AccountMetadata) -> StoreOutcome {
        let state = keychain.biometricState()
        let outcome = store(keys, for: userId, account: account)
        if outcome == .stored {
            defaults.removeObject(forKey: Self.pendingDeleteKey(for: userId))
            turnOn(for: userId, state: state)
        } else {
            deleteItem(for: userId)
        }
        return outcome
    }

    /// After a passphrase unlock with the setting on: replaces the item with the key just
    /// verified. A changed biometric set turns the setting off instead.
    func refresh(_ keys: MasterKey, for userId: LowercaseUUID, account: AccountMetadata) -> StoreOutcome {
        guard isOn(for: userId) else { return .keychainFailed }
        if case .notEnrolled = keychain.availability() {
            turnOff(for: userId)
            return .biometricSetChanged
        }
        if biometricSetChanged(for: userId) {
            turnOff(for: userId)
            return .biometricSetChanged
        }
        let outcome = store(keys, for: userId, account: account)
        if outcome == .stored {
            defaults.removeObject(forKey: Self.pendingDeleteKey(for: userId))
        } else {
            deleteItem(for: userId)
        }
        return outcome
    }

    func confirmUser() async -> BiometricPromptResult {
        await keychain.confirmUser(reason: BiometricCopy.enrolReason)
    }

    func readKey(for userId: LowercaseUUID) async -> BiometricKeyRead {
        await keychain.readKey(for: userId, reason: BiometricCopy.promptReason)
    }

    /// Deletes one user's item. A failure is remembered: that user is offered nothing
    /// until a later try succeeds.
    @discardableResult
    func deleteItem(for userId: LowercaseUUID) -> Bool {
        if keychain.delete(for: userId) {
            defaults.removeObject(forKey: Self.pendingDeleteKey(for: userId))
            return true
        }
        defaults.set(true, forKey: Self.pendingDeleteKey(for: userId))
        return false
    }

    /// Deletes every item. A failure is remembered: nothing is offered to anyone until a
    /// later try succeeds.
    @discardableResult
    func deleteAll() -> Bool {
        if keychain.deleteAll() {
            defaults.removeObject(forKey: Self.pendingSweepKey)
            return true
        }
        defaults.set(true, forKey: Self.pendingSweepKey)
        return false
    }

    // MARK: Restoring

    enum RestoreDecision: Equatable, Sendable {
        case unlock
        /// The item is out of date: a different `keyCheckVersion` on the server, or none
        /// stored. Delete it and ask for the passphrase.
        case stale
        /// The key does not open the key check. Delete it and ask for the passphrase.
        case keyCheckFailed
    }

    /// Whether a key read back may unlock.
    ///
    /// Online (`fresh` is a read made after the prompt): the key check in the fresh
    /// metadata must verify, then the stored `keyCheckVersion` must equal the vault's. A
    /// re-wrap keeps `K`, so after a passphrase change elsewhere the key check still
    /// verifies and only the version shows the change (design §2.2).
    ///
    /// Offline (`fresh` is nil): the key check stored with the item alone decides, as the
    /// design says for a device that cannot reach the server. An item with no stored
    /// version never unlocks, online or not.
    nonisolated static func decide(keys: MasterKey, userId: LowercaseUUID, info: BiometricItemInfo, fresh: AccountMetadata?) -> RestoreDecision {
        guard info.format == BiometricItemInfo.currentFormat, info.userId == userId.value else { return .keyCheckFailed }
        guard let storedVersion = info.keyCheckVersion else { return .stale }
        if let fresh {
            guard fresh.userId == userId else { return .keyCheckFailed }
            guard StoredKeyCheck.select(from: fresh.metadata).verifies(keys, userId: userId) else { return .keyCheckFailed }
            guard
                case .valid(let vault) = VaultMetadata.read(fresh.metadata["vault"]),
                vault.keyCheckVersion == storedVersion
            else { return .stale }
            return .unlock
        }
        guard
            let keyCheck = info.keyCheck, let keyCheckIv = info.keyCheckIv,
            !keyCheck.isEmpty, !keyCheckIv.isEmpty,
            KeyCheck.verify(keys: keys, keyCheck: keyCheck, keyCheckIv: keyCheckIv, userId: userId, format: .v2)
        else { return .keyCheckFailed }
        return .unlock
    }
}
