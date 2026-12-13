import Foundation

/// A UUID in the form the encryption contract uses: lowercase, hyphenated.
///
/// Every AAD and every stored id is lowercase, because the web takes ids from
/// `crypto.randomUUID()` and from Postgres, which both write lowercase. Swift's
/// `UUID.uuidString` is uppercase, and an uppercase id in an AAD makes ciphertext that
/// the web cannot open. Taking this type instead of `String` or `UUID` in every function
/// that builds an AAD keeps that mistake out of reach.
public struct LowercaseUUID: Hashable, Sendable, CustomStringConvertible {
    /// The 36-character lowercase form, as it goes into an AAD.
    public let value: String

    public init(_ uuid: UUID) {
        value = uuid.uuidString.lowercased()
    }

    /// Reads a UUID in any letter case. Returns nil for anything that is not a UUID.
    public init?(_ string: String) {
        // UUID(uuidString:) is lenient about some malformed input on some OS versions,
        // so the length is checked here too.
        guard string.utf8.count == 36, let uuid = UUID(uuidString: string) else { return nil }
        self.init(uuid)
    }

    public var description: String { value }
}
