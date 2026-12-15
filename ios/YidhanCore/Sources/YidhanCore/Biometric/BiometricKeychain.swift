import Foundation

// Face ID unlock (item 106): the Keychain behind a protocol.
//
// The real Keychain (`SystemBiometricKeychain`) is compiled for iOS only, so `swift test`
// on a Mac never reaches the Mac's own Keychain. Tests use a fake.

/// The kind of biometric this device has. Labels use its name.
public enum BiometricKind: String, Equatable, Sendable {
    case faceID
    case touchID
    case opticID

    public var name: String {
        switch self {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        }
    }
}

/// Whether this device can use biometric unlock right now.
public enum BiometricAvailability: Equatable, Sendable {
    case available(BiometricKind)
    /// The device has no passcode. Items stored "when passcode set" cannot exist.
    case noPasscode
    /// The hardware is there, but no face or finger is set up.
    case notEnrolled(BiometricKind)
    /// Too many failed matches. The device passcode unlocks it again.
    case lockedOut(BiometricKind)
    /// No biometric hardware, or the app was refused permission to use it.
    case notAvailable

    public var kind: BiometricKind? {
        switch self {
        case .available(let kind), .notEnrolled(let kind), .lockedOut(let kind): kind
        case .noPasscode, .notAvailable: nil
        }
    }
}

/// How a biometric prompt ended, when it did not succeed or did.
enum BiometricPromptResult: Equatable, Sendable {
    case success
    /// The user, the app or the system cancelled, or the user chose the fallback button.
    /// Counts as nothing: no failed attempt is recorded anywhere.
    case cancelled
    /// The face or finger did not match.
    case failed
    case lockedOut
    /// No hardware, or the permission was refused.
    case notAvailable
    case notEnrolled
    case noPasscode
}

/// What is stored beside `K`, in the item's attributes. It holds no secret: the user id,
/// the vault's `keyCheckVersion` when `K` was stored, and the vault's key check, which is
/// already in the account's metadata. It can be read without a prompt.
struct BiometricItemInfo: Codable, Equatable, Sendable {
    static let currentFormat = 1

    var format: Int
    /// Lowercase.
    var userId: String
    /// `vault.keyCheckVersion` when `K` was stored. An item without one never unlocks.
    var keyCheckVersion: Int?
    /// `vault.keyCheck` and `vault.keyCheckIv` when `K` was stored. Only the offline path
    /// verifies against these; online, the fresh metadata decides.
    var keyCheck: String?
    var keyCheckIv: String?
}

/// What reading `K` back gave.
enum BiometricKeyRead: Sendable {
    case key(MasterKey, BiometricItemInfo)
    /// The prompt did not succeed.
    case prompt(BiometricPromptResult)
    /// The prompt passed, but the item is gone or no longer opens: the biometric set
    /// changed, or the passcode was removed.
    case invalidated
    /// Any other Keychain failure, the device locking between the prompt and the read
    /// included. The item and the setting are kept.
    case failure(Int32)
}

enum BiometricKeychainError: Error, Equatable {
    case status(Int32)
}

/// The Keychain item that holds `K` for one user, behind Face ID.
///
/// Every item is keyed by user id. One item per user. The real one stores `K` with
/// `.biometryCurrentSet` and `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`, never
/// synchronizable.
protocol BiometricKeychain: Sendable {
    func availability() -> BiometricAvailability
    /// A value that changes when a face or finger is added or removed. Nil when the
    /// device cannot say (no biometry, or locked out).
    func biometricState() -> Data?
    /// Shows the biometric prompt with no item behind it. Used to confirm the user before
    /// turning the setting on.
    func confirmUser(reason: String) async -> BiometricPromptResult
    /// Whether an item exists for this user, without a prompt. Only presence: on a
    /// real iPhone the item's attributes cannot be read before the prompt (the simulator
    /// reads them). The attributes arrive with the key, after the prompt, and every
    /// check on them (user, `keyCheckVersion`, key check) runs there.
    func hasItem(for userId: LowercaseUUID) -> Bool
    /// Replaces any item for this user. Shows no prompt.
    func store(_ keys: MasterKey, info: BiometricItemInfo, for userId: LowercaseUUID) throws
    /// Shows the prompt, then reads `K`. Runs the blocking Keychain call off the caller's
    /// thread.
    func readKey(for userId: LowercaseUUID, reason: String) async -> BiometricKeyRead
    /// True when no item is left for this user (deleted, or none was there).
    @discardableResult
    func delete(for userId: LowercaseUUID) -> Bool
    /// Every item this app stored, for every user. True when none is left.
    @discardableResult
    func deleteAll() -> Bool
}
