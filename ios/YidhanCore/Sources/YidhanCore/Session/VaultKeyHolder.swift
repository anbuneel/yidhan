import Foundation

/// Holds the open vault's keys for one signed-in user, in memory only.
///
/// Nothing here is written to disk, the Keychain or anywhere else. Lock, sign-out and
/// auto-lock all end in `clear()`. Keeping keys across launches is item 106 (Face ID),
/// not this type.
///
/// `MasterKey` is a plain value today, so `clear()` drops the reference and does not
/// zero bytes. Session 165-3 owns zeroable key memory; when it lands, this is the
/// holder to cover.
@MainActor
public final class VaultKeyHolder {
    public private(set) var keys: MasterKey?
    public private(set) var userId: LowercaseUUID?

    public init() {}

    public var isEmpty: Bool { keys == nil }

    func hold(_ keys: MasterKey, for userId: LowercaseUUID) {
        self.keys = keys
        self.userId = userId
    }

    func clear() {
        keys = nil
        userId = nil
    }
}
