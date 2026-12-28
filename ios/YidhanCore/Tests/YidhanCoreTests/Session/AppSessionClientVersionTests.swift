import Foundation
import Testing
@testable import YidhanCore

@Suite("AppSession: minimum client version gate")
@MainActor
struct AppSessionClientVersionTests {
    @Test func firstTimeSetupIsBlockedWhenClientOutdatedAndUnblocksWhenFloorLowers() async throws {
        let gateway = FakeAuthGateway()
        gateway.writes = true
        let newUserId = LowercaseUUID("e0000000-0000-4000-8000-0000000000a1")!
        let newStore = FakeAccountStore(userId: newUserId, metadata: [:])
        gateway.add(email: "new@example.test", password: VaultVectors.Account.password, store: newStore)
        gateway.setMinIosVersion(.minVersion(2))

        let storage = InMemoryClientVersionFloorStorage()
        let gate = ClientVersionGate(clientVersion: 1, storage: storage)
        let session = AppSession(gateway: gateway, clientVersionGate: gate)

        await session.start()
        await session.signIn(email: "new@example.test", password: VaultVectors.Account.password)

        #expect(session.screen == .setUp)
        #expect(session.clientOutdated?.client == 1)
        #expect(session.clientOutdated?.min == 2)

        // prepareSetup is refused while outdated — never advances to recoveryKey step.
        await session.prepareSetup(passphrase: "correct horse battery staple", confirmation: "correct horse battery staple")
        #expect(session.setupStep == .passphrase)
        #expect(session.setupRecoveryKey == nil)
        #expect(newStore.writes.isEmpty)

        // Lowering min_ios_version and rechecking unblocks setup.
        gateway.setMinIosVersion(.minVersion(1))
        await session.recheckClientVersion()
        #expect(session.clientOutdated == nil)
        #expect(storage.readFloor() == nil)

        await session.prepareSetup(passphrase: "correct horse battery staple", confirmation: "correct horse battery staple")
        #expect(session.setupStep == .recoveryKey)
        let recoveryKey = try #require(session.setupRecoveryKey)
        session.recoveryKeySaved()

        // If floor rises again before saveSetup, commit is blocked with zero writes.
        gateway.setMinIosVersion(.minVersion(2))
        await session.saveSetup(typedRecoveryKey: recoveryKey)
        #expect(session.setupStep == .confirmRecoveryKey)
        #expect(session.clientOutdated?.min == 2)
        #expect(newStore.writes.isEmpty)
    }

    @Test func backgroundVaultMigrationAndKeyCheckUpgradeSkipSilentlyWhenOutdatedWhileUnlockSucceeds() async throws {
        let gateway = FakeAuthGateway()
        gateway.writes = true
        let unmigrated = Fixtures.web.vault.account("unmigrated")
        let store = unmigrated.store
        gateway.add(email: unmigrated.email, password: VaultVectors.Account.password, store: store)
        gateway.setMinIosVersion(.minVersion(2))

        let gate = ClientVersionGate(clientVersion: 1)
        let session = AppSession(gateway: gateway, clientVersionGate: gate)

        await session.start()
        await session.signIn(email: unmigrated.email, password: VaultVectors.Account.password)
        #expect(session.screen == .locked)

        await session.unlock(passphrase: unmigrated.rightPassphrase)
        await session.followUpsFinished()

        // Unlock itself MUST succeed even when outdated.
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys != nil)
        // Background vault migration, key-check upgrade, and metadata marker are skipped silently.
        #expect(store.writes.isEmpty)
        #expect(gateway.marked.isEmpty)
    }

    @Test func recoveryKeyPassphraseResetRemainsAllowedWhenOutdated() async throws {
        let gateway = FakeAuthGateway()
        gateway.writes = true
        let account = VaultVectors.Account.recovery
        let recoveryKey = Fixtures.web.vault.procedure("recovery-reset").recoveryKey
        let store = account.store
        gateway.add(email: account.email, password: VaultVectors.Account.password, store: store)
        gateway.setMinIosVersion(.minVersion(2))

        let gate = ClientVersionGate(clientVersion: 1)
        _ = gate.apply(.minVersion(2))
        let session = AppSession(gateway: gateway, clientVersionGate: gate)

        await session.start()
        await session.signIn(email: account.email, password: VaultVectors.Account.password)
        #expect(session.screen == .locked)
        #expect(session.clientOutdated?.min == 2)

        // Recovery key unlock opens newPassphrase screen even while outdated.
        session.useRecoveryKey()
        await session.unlock(recoveryKey: recoveryKey)
        #expect(session.screen == .newPassphrase)

        // Saving the new passphrase MUST succeed so the reader is never locked out.
        await session.saveNewPassphrase("new strong recovery passphrase", confirmation: "new strong recovery passphrase")
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys != nil)
        #expect(!store.writes.isEmpty)
    }

    @Test func foregroundRechecksClientVersionWhileOnSetupOrLocked() async throws {
        let gateway = FakeAuthGateway()
        let newUserId = LowercaseUUID("e0000000-0000-4000-8000-0000000000a2")!
        gateway.add(email: "fg@example.test", password: VaultVectors.Account.password, store: FakeAccountStore(userId: newUserId, metadata: [:]))
        gateway.setMinIosVersion(.minVersion(1))

        let gate = ClientVersionGate(clientVersion: 1)
        let session = AppSession(gateway: gateway, clientVersionGate: gate)
        await session.start()
        await session.signIn(email: "fg@example.test", password: VaultVectors.Account.password)
        #expect(session.screen == .setUp)
        #expect(session.clientOutdated == nil)

        // Floor rises while app is in background; returning to foreground rechecks.
        gateway.setMinIosVersion(.minVersion(3))
        session.sceneDidChange(to: .background)
        session.sceneDidChange(to: .active)
        // Wait briefly for the foreground refresh task to settle.
        for _ in 0..<20 where session.clientOutdated == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.clientOutdated?.min == 3)
    }
}
