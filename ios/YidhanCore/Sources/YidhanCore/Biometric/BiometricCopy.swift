import Foundation

/// The words for Face ID unlock. They follow the web's "Remember this browser" row:
/// "Stay unlocked after you close the browser. Only on a device no one else uses."
public enum BiometricCopy {
    /// The settings row and the unlock button.
    public static func settingTitle(_ kind: BiometricKind) -> String {
        "Unlock with \(kind.name)"
    }

    public static func settingHint(_ kind: BiometricKind) -> String {
        "Open your notes with \(kind.name) instead of your passphrase. Only on an iPhone no one else uses. After Lock now or Sign out, you\u{2019}ll need your passphrase once."
    }

    public static func unlockButton(_ kind: BiometricKind) -> String {
        "Unlock with \(kind.name)"
    }

    public static let unlockButtonBusy = "Unlocking\u{2026}"

    /// Asked once, after a passphrase unlock with the setting off.
    public static func inviteTitle(_ kind: BiometricKind) -> String {
        "Use \(kind.name) next time?"
    }

    public static func inviteMessage(_ kind: BiometricKind) -> String {
        "Open your notes with \(kind.name) instead of typing your passphrase. Only on an iPhone no one else uses. You can change this in Settings."
    }

    public static func inviteAccept(_ kind: BiometricKind) -> String {
        "Use \(kind.name)"
    }

    public static let inviteDecline = "Not now"
    public static let inviteNoteTitle = "Not turned on"
    public static let inviteNoteDismiss = "OK"

    /// Shown by the system with Touch ID. Face ID shows the Info.plist text instead.
    public static let promptReason = "Unlock your notes"
    /// Turning the setting on asks for a match first.
    public static let enrolReason = "Turn on unlocking with your face or fingerprint"
    /// The prompt's fallback button. It goes back to the passphrase form.
    public static let fallbackTitle = "Use Passphrase"

    // MARK: On the unlock screen

    /// The stored key is out of date (the passphrase changed elsewhere, or it has no
    /// version) or failed the key check. The item is deleted.
    public static func needsPassphrase(_ kind: BiometricKind) -> String {
        "Enter your passphrase this time. \(kind.name) works again after that."
    }

    public static func notRecognised(_ kind: BiometricKind) -> String {
        "\(kind.name) didn\u{2019}t recognise you. Enter your passphrase."
    }

    public static func lockedOut(_ kind: BiometricKind) -> String {
        "\(kind.name) is locked after too many tries. Enter your passphrase."
    }

    /// A face or finger was added or removed. The setting is turned off.
    public static func changed(_ kind: BiometricKind) -> String {
        "\(kind.name) changed on this iPhone, so it was turned off. Enter your passphrase, then turn it on again in Settings."
    }

    public static func unavailable(_ kind: BiometricKind) -> String {
        "\(kind.name) isn\u{2019}t available right now. Enter your passphrase."
    }

    // MARK: In settings, when turning it on fails

    public static let noPasscode = "Set a passcode for this iPhone first, in the iPhone\u{2019}s Settings."

    public static func notEnrolled(_ kind: BiometricKind) -> String {
        "Set up \(kind.name) in the iPhone\u{2019}s Settings first."
    }

    public static func settingLockedOut(_ kind: BiometricKind) -> String {
        "\(kind.name) is locked after too many tries. Unlock your iPhone with its passcode, then try again."
    }

    public static func notConfirmed(_ kind: BiometricKind) -> String {
        "\(kind.name) wasn\u{2019}t confirmed, so it stays off."
    }

    public static let notAvailable = "This iPhone can\u{2019}t use Face ID or Touch ID for Yidhan. Check that Yidhan is allowed in the iPhone\u{2019}s Settings."

    public static func offline(_ kind: BiometricKind) -> String {
        "You\u{2019}re offline. Turning on \(kind.name) needs a connection."
    }

    /// The account has no vault yet, so there is no `keyCheckVersion` to store.
    public static func needsMigration(_ kind: BiometricKind) -> String {
        "\(kind.name) can\u{2019}t be turned on for this account yet. Lock, unlock with your passphrase, then try again."
    }

    public static func failed(_ kind: BiometricKind) -> String {
        "\(kind.name) couldn\u{2019}t be turned on. It stays off. Try again."
    }
}
