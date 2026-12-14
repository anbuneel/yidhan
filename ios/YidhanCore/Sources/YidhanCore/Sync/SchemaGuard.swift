import Foundation

/// The deployment guard, ported from `src/services/schemaVersion.ts` (item 36).
///
/// Migrations are applied by hand. A client shipped ahead of its migration fails only
/// on writes, silently, while reads keep working. So the app carries the migration
/// level it needs and reads the level the database is at, from `public.schema_version`.
/// When the database is known to be behind, the store refuses every write: local saves,
/// queue changes and the drain.
///
/// "Known" is the point. Offline, unreachable or not provisioned all read as `unknown`,
/// which allows writes. A reader on a train must still be able to write.
public enum SchemaCompatibility: Equatable, Sendable {
    /// The database is at or ahead of what this build needs.
    case ok(appliedVersion: Int)
    /// The database is behind. Writes would block in the queue, so they are refused.
    case databaseBehind(appliedVersion: Int, requiredVersion: Int)
    /// No definite answer. Fails open.
    case unknown(SchemaUnknownReason)
}

public enum SchemaUnknownReason: Equatable, Sendable {
    case offline
    case unreachable
    /// The table exists but holds no row, or the row has no numeric version.
    case notProvisioned
}

/// What a read of `schema_version` came back with. The reader that makes the request
/// lives with the network code; this type keeps the decision here, testable.
public enum SchemaVersionRead: Equatable, Sendable {
    /// The device is offline. The web does not even ask.
    case offline
    /// The row's `version`, when it is a number.
    case version(Int)
    /// No row, or a row whose `version` is not a number.
    case noUsableRow
    /// The request failed. `code` is the Postgres or PostgREST code, when there is one.
    case failed(code: String?, message: String?)
    /// The call threw before any response (a transport failure, say).
    case threw
}

public enum SchemaGuard {
    /// The migration level this iOS build requires. iOS keeps its own number so a
    /// migration only iOS depends on can raise it. Version 1 is the state after
    /// `launch_security_hardening.sql` and `default_user_id_to_auth_uid.sql`, the same
    /// level the web requires today (`REQUIRED_SCHEMA_VERSION`).
    ///
    /// Raise it in the same PR as a migration iOS depends on, and have
    /// `verify_migration_state.sql` read `applied` before that build ships.
    public static let requiredVersion = 1

    /// `evaluateSchemaCompatibility`. Pure.
    public static func evaluate(appliedVersion: Int, requiredVersion: Int = requiredVersion) -> SchemaCompatibility {
        appliedVersion >= requiredVersion
            ? .ok(appliedVersion: appliedVersion)
            : .databaseBehind(appliedVersion: appliedVersion, requiredVersion: requiredVersion)
    }

    /// `blocksWrites`: true only on a definite mismatch.
    public static func blocksWrites(_ compatibility: SchemaCompatibility) -> Bool {
        if case .databaseBehind = compatibility { return true }
        return false
    }

    /// Codes that mean "the table or column is not there", not "the query failed".
    static let missingRelationCodes: Set<String> = ["42P01", "42703", "PGRST205"]

    /// `checkSchemaCompatibility` after the request: turns what came back into an answer.
    /// Every failure lands on `unknown`, except a missing table, which is version 0.
    public static func classify(_ read: SchemaVersionRead, requiredVersion: Int = requiredVersion) -> SchemaCompatibility {
        switch read {
        case .offline:
            return .unknown(.offline)
        case .version(let version):
            return evaluate(appliedVersion: version, requiredVersion: requiredVersion)
        case .noUsableRow:
            return .unknown(.notProvisioned)
        case .threw:
            return .unknown(.unreachable)
        case .failed(let code, let message):
            if isMissingRelation(code: code, message: message) {
                // The table is itself a migration: a database without it is behind.
                return requiredVersion > 0
                    ? .databaseBehind(appliedVersion: 0, requiredVersion: requiredVersion)
                    : .ok(appliedVersion: 0)
            }
            return .unknown(.unreachable)
        }
    }

    /// The web also reads the message here, because PostgREST reports a missing table
    /// through it when its schema cache is stale. This is the one place a message is
    /// read; sync retries never read one.
    static func isMissingRelation(code: String?, message: String?) -> Bool {
        if let code, missingRelationCodes.contains(code) { return true }
        let text = (message ?? "").lowercased()
        return text.contains("schema_version") && (text.contains("does not exist") || text.contains("not find"))
    }
}

/// The app's current schema answer, shared by the store and the drain. Starts as
/// `unknown(.unreachable)`, as the web's `useSchemaGuard` does, so the app works while
/// the check is in flight and if it never answers.
public final class SchemaGate: @unchecked Sendable {
    private let lock = NSLock()
    private var current: SchemaCompatibility

    public init(_ compatibility: SchemaCompatibility = .unknown(.unreachable)) {
        current = compatibility
    }

    public var compatibility: SchemaCompatibility {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func update(_ compatibility: SchemaCompatibility) {
        lock.lock()
        current = compatibility
        lock.unlock()
    }

    public var blocksWrites: Bool { SchemaGuard.blocksWrites(compatibility) }
}
