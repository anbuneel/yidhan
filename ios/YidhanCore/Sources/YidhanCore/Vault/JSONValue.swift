import Foundation

/// Account metadata as untyped JSON.
///
/// The key records and their `vault` object travel in this type from the read to the
/// write. A typed struct keeps only the fields it declares, so a read-then-write through
/// one would delete every field a newer build added. Every write in `Vault/` merges into
/// the raw object instead (`{ ...fresh.raw, ...next }` on the web).
public enum JSONValue: Sendable, Equatable {
    case null
    case bool(Bool)
    case integer(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// The value as JavaScript's `Number.isInteger` and `>= 1` would accept it: `1` and
    /// `1.0` are both the integer 1. Nil for anything else, a boolean and a numeric
    /// string included.
    ///
    /// Capped at 2^53 - 1. Above that a JavaScript number no longer prints as the digits
    /// it was written with, and the version goes into an AAD as text.
    var positiveInteger: Int? {
        let maxSafeInteger = 9_007_199_254_740_991
        switch self {
        case .integer(let value):
            return value >= 1 && value <= maxSafeInteger ? value : nil
        case .double(let value):
            guard let exact = Int(exactly: value), exact >= 1, exact <= maxSafeInteger else { return nil }
            return exact
        default:
            return nil
        }
    }

    /// JavaScript truthiness, for the web's `if (metadata.encryption_salt)` checks.
    public var isTruthy: Bool {
        switch self {
        case .null: false
        case .bool(let value): value
        case .integer(let value): value != 0
        case .double(let value): value != 0 && !value.isNaN
        case .string(let value): !value.isEmpty
        case .array, .object: true
        }
    }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// Byte equality for stored strings. Swift's `==` calls a composed and a decomposed
/// spelling equal; the web's `===` does not.
func sameStoredString(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.elementsEqual(rhs.utf8)
}
