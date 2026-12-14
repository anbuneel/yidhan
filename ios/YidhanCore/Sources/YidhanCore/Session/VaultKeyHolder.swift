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

    /// Run, in order, just before `clear()` wipes a held key: lock, auto-lock and
    /// sign-out. Autosave flushes here, while the key still encrypts.
    private var willClearActions: [(id: Int, action: @MainActor () -> Void)] = []
    private var nextObserverId = 0

    public init() {}

    /// Runs `action` before every later `clear()` that wipes a held key. `cancel()` the
    /// returned value to stop.
    public func observeWillClear(_ action: @escaping @MainActor () -> Void) -> KeyClearObservation {
        nextObserverId += 1
        let id = nextObserverId
        willClearActions.append((id, action))
        return KeyClearObservation { [weak self] in
            self?.willClearActions.removeAll { $0.id == id }
        }
    }

    public var isEmpty: Bool { keys == nil }

    func hold(_ keys: MasterKey, for userId: LowercaseUUID) {
        if let held = self.keys, held !== keys { held.wipe() }
        self.keys = keys
        self.userId = userId
    }

    func clear() {
        if keys != nil {
            for entry in willClearActions { entry.action() }
        }
        keys?.wipe()
        keys = nil
        userId = nil
    }
}

/// Stops a `VaultKeyHolder.observeWillClear` action on `cancel()`. Dropping it does not
/// stop the action, so capture what it calls weakly.
@MainActor
public final class KeyClearObservation {
    private var onCancel: (@MainActor () -> Void)?

    init(onCancel: @escaping @MainActor () -> Void) {
        self.onCancel = onCancel
    }

    public func cancel() {
        onCancel?()
        onCancel = nil
    }
}
