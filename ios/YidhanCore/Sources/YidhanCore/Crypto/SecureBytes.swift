import Foundation

/// Key bytes in memory this library allocates and zeroes itself.
///
/// Swift's `Data` and `[UInt8]` copy on write and may be moved by the runtime, so a
/// value can leave copies behind that nothing can find to zero. A `SecureBytes` owns one
/// heap buffer that is never resized or copied. `wipe()` zeroes it with `memset_s`,
/// which the compiler may not remove, and `deinit` does the same before the memory is
/// freed. Once wiped, every read throws `KeyMemoryError.wiped`.
///
/// What this does not cover, and cannot:
/// - A `SymmetricKey` made from these bytes is CryptoKit's own copy. It is made inside
///   one call and dropped at the end of it. CryptoKit frees its key storage itself.
/// - A `Data` that CryptoKit returns from `AES.GCM.open` is copied in here and then
///   zeroed in place with `wipeInPlace`. That zeroes the buffer `Data` holds when it is
///   uniquely referenced; it cannot reach copies the runtime made before.
/// - The buffer is not `mlock`ed. iOS does not page app memory to disk, and an `mlock`
///   per small buffer would unlock pages shared with other buffers on `munlock`.
///
/// Thread-safe: reads and `wipe()` take a lock, so a wipe from one task never races a
/// read on another.
final class SecureBytes: @unchecked Sendable {
    let count: Int
    private let pointer: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var wiped = false

    /// Test-only: called from `deinit` with the buffer after it is zeroed and before it
    /// is freed, so a test can show that `deinit` wipes. Never set in production code.
    var deinitObserverForTesting: (@Sendable (UnsafeRawBufferPointer) -> Void)?

    /// `count` zero bytes.
    init(zeroedCount count: Int) {
        precondition(count > 0, "SecureBytes needs at least one byte")
        self.count = count
        pointer = UnsafeMutableRawPointer.allocate(byteCount: count, alignment: 16)
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: count)
    }

    /// A copy of `bytes`. The caller still owns, and should wipe, the source.
    convenience init(copying bytes: some Collection<UInt8>) {
        self.init(zeroedCount: bytes.count)
        var index = 0
        let typed = pointer.assumingMemoryBound(to: UInt8.self)
        for byte in bytes {
            typed[index] = byte
            index += 1
        }
    }

    /// Fills a new buffer through `body`, which gets the whole buffer to write into.
    /// If `body` throws, the buffer is wiped and the error is passed on.
    convenience init<E: Error>(count: Int, filling body: (UnsafeMutableRawBufferPointer) throws(E) -> Void) throws(E) {
        self.init(zeroedCount: count)
        do {
            try body(UnsafeMutableRawBufferPointer(start: pointer, count: count))
        } catch {
            wipe()
            throw error
        }
    }

    deinit {
        zero()
        deinitObserverForTesting?(UnsafeRawBufferPointer(start: pointer, count: count))
        pointer.deallocate()
    }

    /// True once `wipe()` has run.
    var isWiped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return wiped
    }

    /// Zeroes the bytes. Every later read throws. Safe to call more than once.
    func wipe() {
        lock.lock()
        defer { lock.unlock() }
        zero()
        wiped = true
    }

    /// Reads the bytes. Throws `KeyMemoryError.wiped` after a wipe. The pointer is valid
    /// only inside `body`; do not keep it or copy the bytes into a `Data` that outlives
    /// the call.
    func withBytes<R, E: Error>(_ body: (UnsafeRawBufferPointer) throws(E) -> R) throws -> R {
        lock.lock()
        defer { lock.unlock() }
        guard !wiped else { throw KeyMemoryError.wiped }
        return try body(UnsafeRawBufferPointer(start: pointer, count: count))
    }

    /// A second buffer holding the same bytes, wiped on its own.
    func copy() throws -> SecureBytes {
        try withBytes { SecureBytes(copying: $0) }
    }

    /// Constant time over the bytes. False when either side is wiped or the lengths
    /// differ. Holds both locks at once, so it always takes them in address order:
    /// `a.constantTimeEquals(b)` and `b.constantTimeEquals(a)` on two threads would
    /// otherwise deadlock.
    func constantTimeEquals(_ other: SecureBytes) -> Bool {
        guard count == other.count, self !== other else { return self === other && !isWiped }
        let (outer, inner) = ObjectIdentifier(self) < ObjectIdentifier(other) ? (self, other) : (other, self)
        let result = try? outer.withBytes { left in
            try inner.withBytes { right in
                var difference: UInt8 = 0
                for index in 0..<count {
                    difference |= left[index] ^ right[index]
                }
                return difference == 0
            }
        }
        return result ?? false
    }

    /// Test-only: the raw buffer whether or not it is wiped, so a test can show the
    /// bytes read as zero after `wipe()`.
    func rawContentsForTesting() -> [UInt8] {
        lock.lock()
        defer { lock.unlock() }
        return Array(UnsafeRawBufferPointer(start: pointer, count: count))
    }

    private func zero() {
        _ = memset_s(pointer, count, 0, count)
    }
}

/// Using key memory after it was wiped.
public enum KeyMemoryError: Error, Equatable, Sendable {
    /// The key was wiped on lock, sign-out or discard. Unlock again.
    case wiped
}

extension Data {
    /// Zeroes this value's buffer in place. Reaches the bytes only when the buffer is
    /// not shared with another `Data`; a copy made earlier keeps its bytes. Best effort,
    /// for the plaintext `Data` CryptoKit returns.
    mutating func wipeInPlace() {
        guard !isEmpty else { return }
        withUnsafeMutableBytes { buffer in
            _ = memset_s(buffer.baseAddress, buffer.count, 0, buffer.count)
        }
    }
}

extension Array where Element == UInt8 {
    /// Zeroes this array's buffer in place, as `Data.wipeInPlace`.
    mutating func wipeInPlace() {
        guard !isEmpty else { return }
        withUnsafeMutableBytes { buffer in
            _ = memset_s(buffer.baseAddress, buffer.count, 0, buffer.count)
        }
    }
}
