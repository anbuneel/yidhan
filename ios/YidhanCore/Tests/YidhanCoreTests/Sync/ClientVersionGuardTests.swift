import Foundation
import Testing
@testable import YidhanCore

@Suite("Client version guard: evaluation, classification, persistence")
struct ClientVersionGuardTests {
    @Test func parsesBuildNumberFromCFBundleVersion() {
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": "1"]) == 1)
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": "42"]) == 42)
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": "  7 \n"]) == 7)
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": 12]) == 12)
        #expect(ClientVersionGuard.clientVersion(from: nil) == 1)
        #expect(ClientVersionGuard.clientVersion(from: [:]) == 1)
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": "0"]) == 1)
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": "-3"]) == 1)
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": "abc"]) == 1)
        #expect(ClientVersionGuard.clientVersion(from: ["CFBundleVersion": true]) == 1)
    }

    @Test func evaluatesBuildNumberAgainstMinimumFloor() {
        #expect(ClientVersionGuard.evaluate(minVersion: 1, clientVersion: 1) == .ok(clientVersion: 1, minVersion: 1))
        #expect(ClientVersionGuard.evaluate(minVersion: 1, clientVersion: 3) == .ok(clientVersion: 3, minVersion: 1))
        #expect(ClientVersionGuard.evaluate(minVersion: 2, clientVersion: 1) == .clientOutdated(clientVersion: 1, minVersion: 2))
        #expect(ClientVersionGuard.blocksSends(.clientOutdated(clientVersion: 1, minVersion: 2)))
        #expect(!ClientVersionGuard.blocksSends(.ok(clientVersion: 2, minVersion: 2)))
        #expect(!ClientVersionGuard.blocksSends(.unknown(.offline)))
        #expect(!ClientVersionGuard.blocksSends(.unknown(.unreachable)))
        #expect(!ClientVersionGuard.blocksSends(.unknown(.notProvisioned)))
    }

    @Test func missingColumn42703FailsOpenAndNeverBlocks() {
        let read = ClientVersionRead.failed(code: "42703", message: #"column schema_version.min_ios_version does not exist"#)
        let status = ClientVersionGuard.classify(read, clientVersion: 1)
        #expect(status == .unknown(.notProvisioned))
        #expect(!ClientVersionGuard.blocksSends(status))

        for code in ["42P01", "PGRST205"] {
            let other = ClientVersionGuard.classify(.failed(code: code, message: nil), clientVersion: 1)
            #expect(other == .unknown(.notProvisioned))
            #expect(!ClientVersionGuard.blocksSends(other))
        }

        let cacheMiss = ClientVersionGuard.classify(
            .failed(code: nil, message: "Could not find the 'min_ios_version' column of 'schema_version' in the schema cache"),
            clientVersion: 1
        )
        #expect(cacheMiss == .unknown(.notProvisioned))
        #expect(!ClientVersionGuard.blocksSends(cacheMiss))
    }

    @Test func networkAndRowErrorsFailOpen() {
        #expect(ClientVersionGuard.classify(.offline, clientVersion: 1) == .unknown(.offline))
        #expect(ClientVersionGuard.classify(.threw, clientVersion: 1) == .unknown(.unreachable))
        #expect(ClientVersionGuard.classify(.noUsableRow, clientVersion: 1) == .unknown(.notProvisioned))
        #expect(ClientVersionGuard.classify(.minVersion(0), clientVersion: 1) == .unknown(.notProvisioned))
        #expect(ClientVersionGuard.classify(.failed(code: "08006", message: "connection failure"), clientVersion: 1) == .unknown(.unreachable))
    }

    @Test func persistsOutdatedFloorAcrossOfflineDropsAndRestartsAndClearsOnUpgradeOrLoweredFloor() {
        let storage = InMemoryClientVersionFloorStorage()
        let gate = ClientVersionGate(clientVersion: 1, storage: storage)
        #expect(!gate.blocksSends)
        #expect(storage.readFloor() == nil)

        // Confirmed outdated persists the floor.
        #expect(gate.apply(.minVersion(3)) == .clientOutdated(clientVersion: 1, minVersion: 3))
        #expect(gate.blocksSends)
        #expect(storage.readFloor() == 3)

        // Offline drop or unreachable check retains the confirmed outdated state.
        #expect(gate.apply(.offline) == .clientOutdated(clientVersion: 1, minVersion: 3))
        #expect(gate.apply(.threw) == .clientOutdated(clientVersion: 1, minVersion: 3))
        #expect(gate.apply(.failed(code: "42703", message: nil)) == .clientOutdated(clientVersion: 1, minVersion: 3))
        #expect(gate.blocksSends)

        // App restart on the same build restores the confirmed floor immediately.
        let restarted = ClientVersionGate(clientVersion: 1, storage: storage)
        #expect(restarted.status == .clientOutdated(clientVersion: 1, minVersion: 3))
        #expect(restarted.blocksSends)

        // Lowering min_ios_version on the server clears the block and persisted floor.
        #expect(restarted.apply(.minVersion(1)) == .ok(clientVersion: 1, minVersion: 1))
        #expect(!restarted.blocksSends)
        #expect(storage.readFloor() == nil)

        // Persisting again and then upgrading the app clears the floor on launch.
        _ = restarted.apply(.minVersion(2))
        #expect(storage.readFloor() == 2)
        let upgraded = ClientVersionGate(clientVersion: 2, storage: storage)
        #expect(!upgraded.blocksSends)
        #expect(storage.readFloor() == nil)
    }

    @Test func syncStatusLineShowsUpdateCaptionAndHidesRetryWhenOutdated() {
        let line = SyncStatusLine.make(
            SyncQueueStatus(blocked: 2, blockedError: "[42501] denied"),
            isOnline: true,
            isStuck: false,
            isRetrying: false,
            databaseBehind: false,
            clientOutdated: true
        )
        #expect(!line.offersRetry)
        #expect(line.retryTitle == nil)
        #expect(line.caption == SyncStatusCopy.waitsForUpdate)
    }

    @Test func recoveryKitCreateAndReplaceBlockedWhenClientOutdated() async throws {
        let userId = LowercaseUUID("e0000000-0000-4000-8000-000000000099")!
        let passphrase = "correct horse battery staple"
        let setup = try AccountSetup.prepare(passphrase: passphrase, userId: userId)
        let store = InMemoryMetadataStore(userId: userId)
        let keys = try await setup.commit(store: store)
        defer { keys.wipe() }

        let gate = ClientVersionGate(clientVersion: 1)
        _ = gate.apply(.minVersion(2))

        // Prepare is blocked before any key is created or replaced.
        await #expect(throws: VaultProcedureError.clientOutdated) {
            _ = try await RecoveryKit.prepare(keys: keys, userId: userId, replacingExisting: true, reader: store, clientVersionGate: gate)
        }

        // Prepare while Ok, then floor rises before commit -> commit is blocked with zero writes.
        _ = gate.apply(.minVersion(1))
        let kit = try await RecoveryKit.prepare(keys: keys, userId: userId, replacingExisting: true, reader: store, clientVersionGate: gate)
        let writesBefore = await store.writeCount
        _ = gate.apply(.minVersion(2))
        await #expect(throws: VaultProcedureError.clientOutdated) {
            try await kit.commit(store: store)
        }
        #expect(await store.writeCount == writesBefore)
        await kit.discard()
    }
}

private actor InMemoryMetadataStore: AccountMetadataStore {
    let userId: LowercaseUUID
    var metadata: [String: JSONValue] = [:]
    private(set) var writeCount = 0

    init(userId: LowercaseUUID) {
        self.userId = userId
    }

    func readAccount() async throws -> AccountMetadata {
        AccountMetadata(userId: userId, metadata: metadata)
    }

    func writeMetadata(_ patch: [String: JSONValue]) async throws {
        writeCount += 1
        for (key, value) in patch {
            metadata[key] = value
        }
    }
}
