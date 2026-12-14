// The real Keychain, for the app only. It is compiled for iOS, never for the Mac that
// runs `swift test`, so no test can read or write the Mac's own Keychain.
#if os(iOS)
import Foundation
import LocalAuthentication
import Security

/// `K` in the Keychain behind Face ID or Touch ID.
///
/// - Access control: `.biometryCurrentSet`, so adding or removing a face or finger makes
///   the item unreadable; `kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly`, so it exists
///   only while the device has a passcode, never moves to another device and is not in
///   a backup.
/// - Never synchronizable. Never in `UserDefaults`.
/// - One generic-password item per user: service `com.yidhan.app.vault-key`, account the
///   lowercase user id. `K` is the item's data; `BiometricItemInfo` (no secret) is its
///   generic attribute, readable without a prompt.
final class SystemBiometricKeychain: BiometricKeychain, @unchecked Sendable {
    static let service = "com.yidhan.app.vault-key"

    func availability() -> BiometricAvailability {
        let context = LAContext()
        var error: NSError?
        let canEvaluate = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        let kind = Self.kind(context.biometryType)
        if canEvaluate, let kind { return .available(kind) }
        guard let error else { return .notAvailable }
        switch LAError.Code(rawValue: error.code) {
        case .passcodeNotSet: return .noPasscode
        case .biometryNotEnrolled: return kind.map { .notEnrolled($0) } ?? .notAvailable
        case .biometryLockout: return kind.map { .lockedOut($0) } ?? .notAvailable
        default: return .notAvailable
        }
    }

    func biometricState() -> Data? {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return nil }
        if #available(iOS 18.0, *) {
            return context.domainState.biometry.stateHash
        }
        return context.evaluatedPolicyDomainState
    }

    func confirmUser(reason: String) async -> BiometricPromptResult {
        let context = Self.promptContext()
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            return .success
        } catch {
            return Self.promptResult(error)
        }
    }

    func info(for userId: LowercaseUUID) -> BiometricItemInfo? {
        var query = Self.query(for: userId)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // Never a prompt here: attributes only, and no interaction allowed.
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard
            status == errSecSuccess,
            let attributes = result as? [String: Any],
            let generic = attributes[kSecAttrGeneric as String] as? Data
        else { return nil }
        return try? JSONDecoder().decode(BiometricItemInfo.self, from: generic)
    }

    func store(_ keys: MasterKey, info: BiometricItemInfo, for userId: LowercaseUUID) throws {
        delete(for: userId)
        var accessError: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            .biometryCurrentSet,
            &accessError
        ) else {
            accessError?.release()
            throw BiometricKeychainError.status(errSecParam)
        }
        let generic = try JSONEncoder().encode(info)
        // A `Data` copy for the Keychain call, zeroed straight after. The Keychain's own
        // bridged copy is out of reach.
        var secret = try keys.withBytes { Data($0) }
        defer { secret.wipeInPlace() }
        var query = Self.query(for: userId)
        query[kSecValueData as String] = secret
        query[kSecAttrAccessControl as String] = access
        query[kSecAttrGeneric as String] = generic
        query[kSecAttrSynchronizable as String] = kCFBooleanFalse
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw BiometricKeychainError.status(status) }
    }

    func readKey(for userId: LowercaseUUID, reason: String) async -> BiometricKeyRead {
        // The prompt first, so its outcome is clear (cancel, no match, lockout). The
        // evaluated context then reads the item without a second prompt.
        let context = Self.promptContext()
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        } catch {
            return .prompt(Self.promptResult(error))
        }
        let box = ContextBox(context: context)
        return await Task.detached(priority: .userInitiated) {
            Self.copyKey(for: userId, context: box.context)
        }.value
    }

    func delete(for userId: LowercaseUUID) {
        SecItemDelete(Self.query(for: userId) as CFDictionary)
    }

    func deleteAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: Private

    private struct ContextBox: @unchecked Sendable {
        let context: LAContext
    }

    private static func query(for userId: LowercaseUUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: userId.value,
        ]
    }

    private static func copyKey(for userId: LowercaseUUID, context: LAContext) -> BiometricKeyRead {
        var query = query(for: userId)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard
                let attributes = result as? [String: Any],
                var secret = attributes[kSecValueData as String] as? Data,
                let generic = attributes[kSecAttrGeneric as String] as? Data,
                let info = try? JSONDecoder().decode(BiometricItemInfo.self, from: generic)
            else { return .failure(errSecDecode) }
            defer { secret.wipeInPlace() }
            guard let keys = try? MasterKey(bytes: secret) else { return .failure(errSecDecode) }
            return .key(keys, info)
        case errSecItemNotFound, errSecAuthFailed, errSecInteractionNotAllowed:
            // The prompt passed, so the item is gone or no longer opens for this
            // biometric set.
            return .invalidated
        case errSecUserCanceled:
            return .prompt(.cancelled)
        default:
            return .failure(status)
        }
    }

    private static func promptContext() -> LAContext {
        let context = LAContext()
        context.localizedFallbackTitle = BiometricCopy.fallbackTitle
        return context
    }

    private static func kind(_ type: LABiometryType) -> BiometricKind? {
        switch type {
        case .faceID: .faceID
        case .touchID: .touchID
        case .opticID: .opticID
        case .none: nil
        @unknown default: nil
        }
    }

    private static func promptResult(_ error: any Error) -> BiometricPromptResult {
        guard let error = error as? LAError else { return .failed }
        switch error.code {
        case .userCancel, .appCancel, .systemCancel, .userFallback, .notInteractive:
            return .cancelled
        case .authenticationFailed:
            return .failed
        case .biometryLockout:
            return .lockedOut
        case .biometryNotEnrolled:
            return .notEnrolled
        case .passcodeNotSet:
            return .noPasscode
        default:
            return .notAvailable
        }
    }
}
#endif
