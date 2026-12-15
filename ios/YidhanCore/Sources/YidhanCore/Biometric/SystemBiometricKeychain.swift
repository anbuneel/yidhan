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
///   generic attribute, returned with `K` after the prompt. Before the prompt a device
///   says only whether the item exists (the simulator returns the attributes too).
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

    func hasItem(for userId: LowercaseUUID) -> Bool {
        Self.presence(lookupStatus(for: userId))
    }

    /// The raw status of a no-prompt lookup. On a device an item behind Face ID answers
    /// `errSecInteractionNotAllowed`: it exists, and reading it would need the prompt.
    /// The simulator answers `errSecSuccess`. Only `errSecItemNotFound` means none.
    func lookupStatus(for userId: LowercaseUUID) -> OSStatus {
        var query = Self.query(for: userId)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // Never a prompt here: no interaction allowed, and nothing returned.
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        return SecItemCopyMatching(query as CFDictionary, nil)
    }

    /// Any answer but "not found" counts as present: the button is offered, and the read
    /// after the prompt decides. An item that no longer opens turns the setting off there.
    static func presence(_ status: OSStatus) -> Bool {
        status != errSecItemNotFound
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
        // `K` goes to the Keychain in an `NSMutableData`: a reference type, so the query
        // holds this same buffer, not a copy, and `resetBytes` below zeroes the bytes the
        // query held. (A Swift `Data` would be copied on write, and wiping it would zero
        // only the copy.) What Security copies inside `SecItemAdd` is out of reach.
        let secret = NSMutableData(length: MasterKey.byteCount)!
        defer { secret.resetBytes(in: NSRange(location: 0, length: secret.length)) }
        try keys.withBytes { bytes in
            secret.replaceBytes(in: NSRange(location: 0, length: bytes.count), withBytes: bytes.baseAddress!)
        }
        var query = Self.query(for: userId)
        query[kSecValueData as String] = secret
        query[kSecAttrAccessControl as String] = access
        query[kSecAttrGeneric as String] = generic
        query[kSecAttrSynchronizable as String] = kCFBooleanFalse
        let status = SecItemAdd(query as CFDictionary, nil)
        query = [:]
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

    @discardableResult
    func delete(for userId: LowercaseUUID) -> Bool {
        Self.deleted(SecItemDelete(Self.query(for: userId) as CFDictionary))
    }

    @discardableResult
    func deleteAll() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
        ]
        return Self.deleted(SecItemDelete(query as CFDictionary))
    }

    /// A delete succeeded when nothing is left: deleted now, or nothing was there.
    private static func deleted(_ status: OSStatus) -> Bool {
        status == errSecSuccess || status == errSecItemNotFound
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
        // The prompt has passed on this context. No second prompt: if the item needs
        // one now, the read fails instead.
        context.interactionNotAllowed = true
        var query = query(for: userId)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            // `K` arrives in an immutable `CFData` that Security allocated. It cannot be
            // zeroed from here. It is copied once into a `MasterKey` (memory this library
            // zeroes) and the result is released straight after, on every path.
            defer { result = nil }
            guard let attributes = result as? [String: Any] else { return .failure(errSecDecode) }
            guard
                let generic = attributes[kSecAttrGeneric as String] as? Data,
                let info = try? JSONDecoder().decode(BiometricItemInfo.self, from: generic)
            else { return .failure(errSecDecode) }
            guard
                let secret = attributes[kSecValueData as String] as? NSData,
                secret.length == MasterKey.byteCount,
                let keys = try? MasterKey(bytes: UnsafeRawBufferPointer(start: secret.bytes, count: secret.length))
            else { return .failure(errSecDecode) }
            return .key(keys, info)
        case errSecItemNotFound, errSecAuthFailed:
            // The prompt passed, so the item is gone or no longer opens for this
            // biometric set.
            return .invalidated
        case errSecUserCanceled:
            return .prompt(.cancelled)
        default:
            // errSecInteractionNotAllowed among them: the device locked between the
            // prompt and the read. The item is fine; keep it and the setting.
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
