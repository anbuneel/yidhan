import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// Shared pieces for the 169-1 write tests: the vault procedure vectors from
// web-vectors.json, a session signed in against the recording client, and checks on what
// the fake server holds. Every key, passphrase and id here is fake.

/// The procedure vectors the web wrote (`vault.procedures` in web-vectors.json).
struct VectorProcedures: Decodable {
    struct Procedure: Decodable {
        let name: String
        let userId: String
        let masterKeyHex: String
        let before: [String: JSONValue]
        let writes: [[String: JSONValue]]
        let passphrase: String?
        let recoveryKeyText: String?
        let replacedRecoveryKeyText: String?
        let oldPassphrase: String?
        let newPassphrase: String?
    }
    private struct File: Decodable {
        struct Vault: Decodable { let procedures: [Procedure] }
        let vault: Vault
    }

    static let all: [Procedure] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // YidhanSupabaseTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // YidhanCore
            .deletingLastPathComponent() // ios
            .deletingLastPathComponent() // the repo root
            .appendingPathComponent("tests/contract-fixtures/web-vectors.json")
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).vault.procedures
        } catch {
            fatalError("web-vectors.json did not load: \(error)")
        }
    }()

    static func named(_ name: String) -> Procedure {
        guard let procedure = all.first(where: { $0.name == name }) else { fatalError("no procedure vector named \(name)") }
        return procedure
    }

    /// The account the web's recovery reset started from: migrated, with a recovery wrap
    /// opened by `recoveryKeyText`, and an unknown field inside `vault`.
    static var recoveryAccount: FakeSupabaseServer.Account {
        let reset = named("recovery-reset")
        return FakeSupabaseServer.Account(email: "recovery@example.invalid", password: VectorAccounts.password, userId: reset.userId, metadata: reset.before)
    }
}

/// A reader over metadata already in hand, for checking what the server holds.
struct StaticReader: AccountMetadataReader {
    let account: AccountMetadata
    func readAccount() async throws -> AccountMetadata { account }
}

extension Recorder {
    /// The writes the recorder let through, in order.
    var writes: [RecordedRequest] { requests.filter { $0.method == "PUT" } }

    /// The `data` object of each write.
    var writtenData: [[String: JSONValue]] {
        writes.compactMap { request in
            guard case .object(let body)? = try? JSONDecoder().decode(JSONValue.self, from: request.body) else { return nil }
            return body["data"]?.objectValue
        }
    }

    func account(_ userId: String) -> AccountMetadata {
        AccountMetadata(userId: LowercaseUUID(userId)!, metadata: server.metadata(userId: userId) ?? [:])
    }
}

@MainActor
enum WriteSession {
    /// A session signed in and on the unlock screen, over a recorder that allows the one
    /// metadata write.
    static func signedIn(_ account: FakeSupabaseServer.Account, recorder: Recorder) async -> AppSession {
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: account.password)
        #expect(session.screen == .locked)
        return session
    }

    static func signedIn(_ account: VectorAccounts.Account, recorder: Recorder) async -> AppSession {
        await signedIn(
            FakeSupabaseServer.Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: account.metadata),
            recorder: recorder
        )
    }

    /// The recovery account, opened with its recovery key and on the new-passphrase
    /// screen.
    static func inRecovery(recorder: Recorder) async -> AppSession {
        let session = await signedIn(VectorProcedures.recoveryAccount, recorder: recorder)
        session.useRecoveryKey()
        await session.unlock(recoveryKey: VectorProcedures.named("recovery-reset").recoveryKeyText!)
        #expect(session.screen == .newPassphrase)
        return session
    }
}

/// Which way a passphrase opens the account as the server holds it now, or nil.
func unlockPath(_ passphrase: String, _ account: AccountMetadata) -> PassphraseUnlock.Path? {
    guard case .unlocked(let unlocked)? = try? PassphraseUnlock.unlock(passphrase: passphrase, account: account) else { return nil }
    unlocked.followUp.wipe()
    return unlocked.path
}

/// Whether a recovery key opens the account as the server holds it now.
func recoveryKeyOpens(_ text: String, _ account: AccountMetadata) async -> Bool {
    guard case .opened(let pending)? = try? await RecoveryUnlock.unlock(recoveryKeyText: text, cached: account, reader: StaticReader(account: account)) else {
        return false
    }
    await pending.discard()
    return true
}

/// Byte-for-byte equality of two metadata objects, as the store compares them.
func sameBytes(_ lhs: [String: JSONValue]?, _ rhs: [String: JSONValue]?) -> Bool {
    SupabaseMetadataStore.storedEqual(lhs.map(JSONValue.object), rhs.map(JSONValue.object))
}

/// A clock the test moves by hand, for auto-lock.
@MainActor
final class WriteTestClock {
    var current = ContinuousClock.now

    func advance(by duration: Duration) {
        current = current.advanced(by: duration)
    }

    var now: @MainActor () -> ContinuousClock.Instant { { [unowned self] in self.current } }
}
