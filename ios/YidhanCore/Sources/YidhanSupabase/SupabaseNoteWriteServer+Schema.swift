import Foundation
import YidhanCore

/// The schema check's read (168-5): `from('schema_version').select('version').maybeSingle()`,
/// as `checkSchemaCompatibility` sends it on the web. It goes through the same `send` as
/// the writes, so it shares their rules: `EditingPermission` first, the stored session's
/// user checked before anything is sent, and the refresh rule. No other account sends it.
///
/// The answer is a `SchemaVersionRead`; `SchemaGuard.classify` decides what it means.
extension SupabaseNoteWriteServer {
    public func readSchemaVersion() async -> SchemaVersionRead {
        let reply: Reply
        do {
            reply = try await send(Request(method: "GET", table: "schema_version", query: [("select", "version")], headers: [
                "Accept": "application/json",
                "Accept-Profile": "public",
            ], body: nil))
        } catch let failure as SyncFailure {
            // No connection: the web does not even ask (`navigator.onLine`).
            if let code = failure.urlError, code == .notConnectedToInternet || code == .networkConnectionLost || code == .dataNotAllowed {
                return .offline
            }
            return .threw
        } catch {
            return .threw
        }
        if let error = reply.error {
            return .failed(code: error.code, message: error.message)
        }
        guard let rows = (try? JSONSerialization.jsonObject(with: reply.data)) as? [[String: Any]] else { return .threw }
        // `maybeSingle()` on a read: more than one row is an error.
        guard rows.count <= 1 else { return .failed(code: "PGRST116", message: nil) }
        guard let row = rows.first, let number = row["version"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return .noUsableRow
        }
        let value = number.doubleValue
        guard value.rounded() == value, abs(value) < 1e9 else { return .noUsableRow }
        return .version(Int(value))
    }

    /// Reads `schema_version.min_ios_version` in a request separate from `version`
    /// (P2 PR 3). Failing (including `42703`) carries on and never becomes `databaseBehind`.
    public func readMinIosVersion() async -> ClientVersionRead {
        let reply: Reply
        do {
            reply = try await send(Request(method: "GET", table: "schema_version", query: [("select", "min_ios_version")], headers: [
                "Accept": "application/json",
                "Accept-Profile": "public",
            ], body: nil))
        } catch let failure as SyncFailure {
            if let code = failure.urlError, code == .notConnectedToInternet || code == .networkConnectionLost || code == .dataNotAllowed {
                return .offline
            }
            return .threw
        } catch {
            return .threw
        }
        if let error = reply.error {
            return .failed(code: error.code, message: error.message)
        }
        return Self.parseMinIosVersion(reply.data)
    }

    static func parseMinIosVersion(_ data: Data) -> ClientVersionRead {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return .threw }
        guard rows.count <= 1 else { return .failed(code: "PGRST116", message: nil) }
        guard let row = rows.first, let number = row["min_ios_version"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return .noUsableRow
        }
        let value = number.doubleValue
        guard value.rounded() == value, value >= 1, value < 1e9 else { return .noUsableRow }
        return .minVersion(Int(value))
    }
}
