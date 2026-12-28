import Foundation

/// Advisory minimum iOS client version gate (`docs/plans/2026-11-07-public-launch-plan.md`,
/// "Cross-platform launch gates", and `DECISIONS.md`, 2026-12-27).
///
/// Separate from `SchemaGuard` (`schema_version.version`):
/// - Reads `schema_version.min_ios_version` in a separate fail-open request so a missing
///   column (`42703`) carries on and never becomes `databaseBehind`.
/// - Compares against the iOS build number (`CFBundleVersion` / `CURRENT_PROJECT_VERSION`).
/// - Enters a separate `clientOutdated` state that blocks outgoing sync sends, creating
///   new letters, creating/replacing recovery keys, Settings passphrase change and
///   first-time setup, skips background vault/key-check upgrades silently, and keeps
///   local reads, search, local saves, pulls, export, Stop sharing, account deletion and
///   recovery-key passphrase reset working.
/// - Persists a confirmed outdated floor across offline drops and app restarts, and
///   clears it on upgrade or when the server lowers `min_ios_version`.
public enum ClientVersionStatus: Equatable, Sendable {
    /// This build meets the server's minimum iOS version. Sending is allowed.
    case ok(clientVersion: Int, minVersion: Int)
    /// This build is older than `schema_version.min_ios_version`.
    case clientOutdated(clientVersion: Int, minVersion: Int)
    /// No definite answer (offline, network error, or column not provisioned yet).
    /// Fails open unless a prior check already confirmed this build is outdated.
    case unknown(ClientVersionUnknownReason)
}

public enum ClientVersionUnknownReason: Equatable, Sendable {
    case offline
    case unreachable
    /// The column or row is missing or has no usable integer value.
    case notProvisioned
}

/// What a read of `schema_version.min_ios_version` came back with.
public enum ClientVersionRead: Equatable, Sendable {
    /// The device is offline.
    case offline
    /// The row's `min_ios_version`, when it is a positive integer.
    case minVersion(Int)
    /// No row, or a row whose `min_ios_version` is not a positive integer.
    case noUsableRow
    /// The request failed. `code` is the Postgres or PostgREST code, when there is one.
    case failed(code: String?, message: String?)
    /// The call threw before any response.
    case threw
}

/// Thrown when an outgoing write is refused because this build is below `min_ios_version`.
public struct ClientOutdatedError: Error, Equatable, Sendable {
    public let clientVersion: Int
    public let minVersion: Int

    public init(clientVersion: Int, minVersion: Int) {
        self.clientVersion = clientVersion
        self.minVersion = minVersion
    }
}

public enum ClientVersionGuard {
    /// Fallback build number when `CFBundleVersion` is absent (for example in unit tests).
    public static let defaultClientVersion = 1

    /// Parses the iOS build number (`CFBundleVersion`, matching `CURRENT_PROJECT_VERSION`).
    /// Falls back to `defaultClientVersion` when absent or not a positive integer.
    public static func clientVersion(from infoDictionary: [String: Any]?) -> Int {
        guard let raw = infoDictionary?["CFBundleVersion"] else { return defaultClientVersion }
        if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Int(trimmed), value >= 1 { return value }
            return defaultClientVersion
        }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            let value = number.doubleValue
            if value.rounded() == value, value >= 1, value < 1e9 { return Int(value) }
        }
        return defaultClientVersion
    }

    /// Pure comparison of this build against `min_ios_version`.
    public static func evaluate(minVersion: Int, clientVersion: Int) -> ClientVersionStatus {
        clientVersion >= minVersion
            ? .ok(clientVersion: clientVersion, minVersion: minVersion)
            : .clientOutdated(clientVersion: clientVersion, minVersion: minVersion)
    }

    /// True only when this build is confirmed older than `min_ios_version`.
    public static func blocksSends(_ status: ClientVersionStatus) -> Bool {
        if case .clientOutdated = status { return true }
        return false
    }

    /// Codes that mean the table or `min_ios_version` column is not provisioned yet.
    /// Every one of them fails open as `.unknown(.notProvisioned)` — never `databaseBehind`.
    static let missingColumnOrTableCodes: Set<String> = ["42703", "42P01", "PGRST205"]

    /// Turns a `ClientVersionRead` into a `ClientVersionStatus`.
    /// Every failure (including `42703`) lands on `.unknown`, never `databaseBehind`.
    public static func classify(_ read: ClientVersionRead, clientVersion: Int) -> ClientVersionStatus {
        switch read {
        case .offline:
            return .unknown(.offline)
        case .minVersion(let minVersion):
            guard minVersion >= 1 else { return .unknown(.notProvisioned) }
            return evaluate(minVersion: minVersion, clientVersion: clientVersion)
        case .noUsableRow:
            return .unknown(.notProvisioned)
        case .threw:
            return .unknown(.unreachable)
        case .failed(let code, let message):
            if isMissingColumnOrTable(code: code, message: message) {
                return .unknown(.notProvisioned)
            }
            return .unknown(.unreachable)
        }
    }

    static func isMissingColumnOrTable(code: String?, message: String?) -> Bool {
        if let code, missingColumnOrTableCodes.contains(code) { return true }
        let text = (message ?? "").lowercased()
        let mentionsTarget = text.contains("min_ios_version") || text.contains("schema_version")
        return mentionsTarget && (text.contains("does not exist") || text.contains("not find"))
    }
}

/// Persists a confirmed outdated `min_ios_version` floor across offline drops and restarts.
/// Holds only a single integer — no secrets and no account data.
public protocol ClientVersionFloorStorage: Sendable {
    func readFloor() -> Int?
    func writeFloor(_ minVersion: Int?)
}

/// `UserDefaults`-backed floor storage for the app.
public final class UserDefaultsClientVersionFloorStorage: ClientVersionFloorStorage, @unchecked Sendable {
    public static let defaultKey = "yidhan_ios_client_outdated_floor"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    public func readFloor() -> Int? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.integer(forKey: key)
        return value >= 1 ? value : nil
    }

    public func writeFloor(_ minVersion: Int?) {
        if let minVersion, minVersion >= 1 {
            defaults.set(minVersion, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// In-memory floor storage for tests.
public final class InMemoryClientVersionFloorStorage: ClientVersionFloorStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var floor: Int?

    public init(initialFloor: Int? = nil) {
        floor = initialFloor
    }

    public func readFloor() -> Int? {
        lock.withLock { floor }
    }

    public func writeFloor(_ minVersion: Int?) {
        lock.withLock { floor = minVersion }
    }
}

/// Shared, thread-safe client version state for the app session, sync engine and letter sheet.
///
/// Separate from `SchemaGate`: never blocks local saves or pulls.
/// Retains a confirmed `clientOutdated` floor across offline drops and app restarts until
/// either this build is upgraded (`clientVersion >= persistedFloor`) or a live read returns
/// `.ok` (server lowered `min_ios_version`).
public final class ClientVersionGate: @unchecked Sendable {
    public let clientVersion: Int

    private let lock = NSLock()
    private let storage: (any ClientVersionFloorStorage)?
    private var current: ClientVersionStatus
    private var observers: [UUID: @Sendable (ClientVersionStatus) -> Void] = [:]

    public init(
        clientVersion: Int = ClientVersionGuard.defaultClientVersion,
        storage: (any ClientVersionFloorStorage)? = nil
    ) {
        let normalizedVersion = max(1, clientVersion)
        self.clientVersion = normalizedVersion
        self.storage = storage
        if let persisted = storage?.readFloor() {
            if normalizedVersion < persisted {
                current = .clientOutdated(clientVersion: normalizedVersion, minVersion: persisted)
            } else {
                // This build is now at or above the persisted floor (app was upgraded).
                storage?.writeFloor(nil)
                current = .unknown(.unreachable)
            }
        } else {
            current = .unknown(.unreachable)
        }
    }

    public var status: ClientVersionStatus {
        lock.withLock { current }
    }

    public var blocksSends: Bool {
        ClientVersionGuard.blocksSends(status)
    }

    public var outdatedVersions: (client: Int, min: Int)? {
        if case .clientOutdated(let client, let min) = status {
            return (client, min)
        }
        return nil
    }

    /// Throws `ClientOutdatedError` when this build is confirmed outdated.
    public func checkSendable() throws {
        if case .clientOutdated(let client, let min) = status {
            throw ClientOutdatedError(clientVersion: client, minVersion: min)
        }
    }

    /// Classifies a fresh `ClientVersionRead` and applies it to the gate.
    @discardableResult
    public func apply(_ read: ClientVersionRead) -> ClientVersionStatus {
        update(ClientVersionGuard.classify(read, clientVersion: clientVersion))
    }

    /// Updates the gate, persisting or clearing the outdated floor as appropriate, and
    /// retaining a confirmed `.clientOutdated` state when a recheck lands on `.unknown`.
    @discardableResult
    public func update(_ incoming: ClientVersionStatus) -> ClientVersionStatus {
        let (next, changed, listeners): (ClientVersionStatus, Bool, [@Sendable (ClientVersionStatus) -> Void]) = lock.withLock {
            var resolved = incoming
            switch incoming {
            case .clientOutdated(_, let minVersion):
                storage?.writeFloor(minVersion)
            case .ok:
                storage?.writeFloor(nil)
            case .unknown:
                if case .clientOutdated(_, let persistedMin) = current, clientVersion < persistedMin {
                    // Retain confirmed outdated restriction across offline drops or unreachable checks.
                    resolved = current
                }
            }
            let didChange = resolved != current
            current = resolved
            return (resolved, didChange, didChange ? Array(observers.values) : [])
        }
        if changed {
            for listener in listeners { listener(next) }
        }
        return next
    }

    /// Registers a listener notified whenever `status` changes.
    @discardableResult
    public func observe(_ listener: @escaping @Sendable (ClientVersionStatus) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = listener }
        return id
    }

    public func removeObserver(_ id: UUID) {
        lock.withLock { _ = observers.removeValue(forKey: id) }
    }
}
