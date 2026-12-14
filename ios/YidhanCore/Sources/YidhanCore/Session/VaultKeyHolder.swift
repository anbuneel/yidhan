import Foundation

/// Holds the open vault's keys for one signed-in user, in memory only.
///
/// Nothing here is written to disk, the Keychain or anywhere else. Lock, sign-out and
/// auto-lock all end in `clear()`. Keeping keys across launches is item 106 (Face ID),
/// not this type.
///
/// `clear()` wipes the key before it lets go. `MasterKey` is a reference type on memory
/// it zeroes, so a reference handed out earlier reads as wiped too: its accessors throw
/// `KeyMemoryError.wiped` and its decrypts return `.locked`.
@MainActor
public final class VaultKeyHolder {
    public private(set) var keys: MasterKey?
    public private(set) var userId: LowercaseUUID?

    public init() {}

    public var isEmpty: Bool { keys == nil }

    func hold(_ keys: MasterKey, for userId: LowercaseUUID) {
        if let held = self.keys, held !== keys { held.wipe() }
        self.keys = keys
        self.userId = userId
    }

    func clear() {
        keys?.wipe()
        keys = nil
        userId = nil
    }
}
