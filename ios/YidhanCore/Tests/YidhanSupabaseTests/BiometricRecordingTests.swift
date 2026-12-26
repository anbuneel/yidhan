import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// Item 106 through the real Supabase gateway and the recording client: turning Face ID
// on and unlocking with it write nothing to the server; the recovery key and the
// passphrase are never stored; a migration this device runs gives the item its version.
// The Keychain is a dictionary in memory. Every key, passphrase and id is fake.

/// A Keychain in memory. Records every store.
final class MemoryKeychain: BiometricKeychain, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: (key: Data, info: BiometricItemInfo)] = [:]
    private var stored: [(key: Data, info: BiometricItemInfo)] = []

    func availability() -> BiometricAvailability { .available(.faceID) }
    func biometricState() -> Data? { Data([7]) }
    func confirmUser(reason: String) async -> BiometricPromptResult { .success }
    func hasItem(for userId: LowercaseUUID) -> Bool { lock.withLock { items[userId.value] != nil } }

    func store(_ keys: MasterKey, info: BiometricItemInfo, for userId: LowercaseUUID) throws {
        let key = keys.bytes
        lock.withLock {
            stored.append((key, info))
            items[userId.value] = (key, info)
        }
    }

    func readKey(for userId: LowercaseUUID, reason: String) async -> BiometricKeyRead {
        lock.withLock {
            guard let item = items[userId.value], let keys = try? MasterKey(bytes: item.key) else { return .invalidated }
            return .key(keys, item.info)
        }
    }

    func delete(for userId: LowercaseUUID) -> Bool { lock.withLock { items[userId.value] = nil }; return true }
    func deleteAll() -> Bool { lock.withLock { items = [:] }; return true }

    var storedKeys: [Data] { lock.withLock { stored.map(\.key) } }
    var storedInfos: [BiometricItemInfo] { lock.withLock { stored.map(\.info) } }
    func item(_ userId: String) -> (key: Data, info: BiometricItemInfo)? { lock.withLock { items[userId] } }
}

final class SuiteDefaults {
    let name: String
    let defaults: UserDefaults

    init() {
        name = "yidhan-test-biometric-recording-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.set(true, forKey: BiometricUnlock.installMarkerKey)
    }

    deinit { defaults.removePersistentDomain(forName: name) }
}

private func unhexed(_ hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        data.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return data
}

@MainActor
@Suite("Recording client: Face ID writes nothing")
struct BiometricRecordingTests {
    @Test func turningFaceIDOnAndUnlockingWithItSendNoWrite() async throws {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        PulledFixtures.seed(recorder.server, account: account, count: 2)
        let keychain = MemoryKeychain()
        let defaults = SuiteDefaults()
        let session = AppSession(gateway: recorder.gateway())
        session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))

        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        await session.setBiometricUnlock(true)
        #expect(session.biometricSetting?.isOn == true)
        session.lock(reason: .autoLock)
        #expect(session.biometricOffer == .faceID)
        await session.unlockWithBiometrics()
        #expect(session.screen == .unlocked)
        await session.loadLibrary()
        #expect(session.library.notes.count == 2)
        // A passphrase unlock with the setting on re-stores the key after one more read.
        session.lock(reason: .autoLock)
        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        await session.signOut()

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.requests.allSatisfy { ["GET", "POST"].contains($0.method) })
        #expect(recorder.requests.filter { $0.method == "POST" }.map(\.path) == ["/auth/v1/token", "/auth/v1/logout"])
        #expect(recorder.linesWithoutMarker == [
            "POST /auth/v1/token?grant_type=password",
            "GET vault", // the setup check
            "GET vault", // the passphrase unlock; the setting is off, so no re-store

            "GET vault", // turning Face ID on
            "GET vault", // the Face ID unlock's fresh read
        ] + PulledFixtures.pull() + [
            "GET vault", // the second passphrase unlock
            "GET vault", // the re-store after it
            "POST /auth/v1/logout?scope=global",
        ])
        // Each passphrase unlock asked about the marker, and Face ID did not.
        #expect(recorder.requests.filter { $0.path == "/auth/v1/user" }.count == 2)
        // Every key stored is K itself.
        #expect(keychain.storedKeys.count == 2)
        #expect(keychain.storedKeys.allSatisfy { $0 == unhexed(account.masterKeyHex!) })
        // Sign-out left no item.
        #expect(keychain.item(account.userId) == nil)
    }

    @Test func theRecoveryKeyAndThePassphraseAreNeverStoredAndTheReWrapDeletesTheItem() async throws {
        let reset = VectorProcedures.named("recovery-reset")
        let newPassphrase = "Fake ios passphrase 05"
        let recorder = Recorder(policy: MetadataWritePolicy())
        let keychain = MemoryKeychain()
        let defaults = SuiteDefaults()
        recorder.server.add(VectorProcedures.recoveryAccount)
        let session = AppSession(gateway: recorder.gateway())
        session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))
        await session.start()
        await session.signIn(email: VectorProcedures.recoveryAccount.email, password: VectorAccounts.password)
        await session.unlock(passphrase: try #require(reset.oldPassphrase))
        #expect(session.screen == .unlocked)
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        await session.setBiometricUnlock(true)
        #expect(keychain.item(reset.userId)?.info.keyCheckVersion == 1)
        session.lock(reason: .autoLock)
        let storesBefore = keychain.storedKeys.count

        session.useRecoveryKey()
        await session.unlock(recoveryKey: try #require(reset.recoveryKeyText))
        #expect(session.screen == .newPassphrase)
        #expect(keychain.storedKeys.count == storesBefore)
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        await session.biometricWorkFinished()
        // keyCheckVersion rose to 2 on this device: the old item is deleted, not replaced.
        #expect(keychain.item(reset.userId) == nil)
        #expect(keychain.storedKeys.count == storesBefore)

        // The next passphrase unlock stores K again, with the new version.
        session.lock(reason: .autoLock)
        await session.unlock(passphrase: newPassphrase)
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        #expect(keychain.item(reset.userId)?.info.keyCheckVersion == 2)

        // Nothing but K was ever stored: not the recovery key, not a passphrase.
        let key = unhexed(reset.masterKeyHex)
        #expect(keychain.storedKeys.allSatisfy { $0 == key })
        let infos = try keychain.storedInfos.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        for text in [reset.recoveryKeyText!, reset.oldPassphrase!, newPassphrase] {
            #expect(infos.allSatisfy { !$0.contains(text) })
        }
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        // The one write is the re-wrap. Face ID added none.
        #expect(recorder.writes.count == 1)
    }

    @Test func aReWrapWhoseAnswerIsLostStillLeavesNoItemAndCancelOffersNothing() async throws {
        let reset = VectorProcedures.named("recovery-reset")
        let newPassphrase = "Fake ios passphrase 05"
        let recorder = Recorder(policy: MetadataWritePolicy())
        let keychain = MemoryKeychain()
        let defaults = SuiteDefaults()
        recorder.server.add(VectorProcedures.recoveryAccount)
        let session = AppSession(gateway: recorder.gateway())
        session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))
        await session.start()
        await session.signIn(email: VectorProcedures.recoveryAccount.email, password: VectorAccounts.password)
        await session.unlock(passphrase: try #require(reset.oldPassphrase))
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        await session.setBiometricUnlock(true)
        session.lock(reason: .autoLock)
        #expect(session.biometricOffer == .faceID)

        session.useRecoveryKey()
        await session.unlock(recoveryKey: try #require(reset.recoveryKeyText))
        // The write lands on the server; its answer is lost.
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.mayNotHaveSaved)
        // The old key, version 1, is gone although the save did not finish.
        #expect(keychain.item(reset.userId) == nil)

        session.cancelRecovery()
        #expect(session.screen == .locked)
        #expect(session.biometricOffer == nil)
    }

    @Test func aMigrationThisUnlockRanGivesTheItemItsVersion() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let keychain = MemoryKeychain()
        let defaults = SuiteDefaults()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        // The setting was turned on before (it survives in UserDefaults); the account has
        // no vault yet.
        defaults.defaults.set(Data([7]), forKey: BiometricUnlock.settingKey(for: LowercaseUUID(account.userId)!))
        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
        await session.biometricWorkFinished()

        #expect(recorder.writes.count == 1) // the migration
        #expect(keychain.item(account.userId)?.info.keyCheckVersion == 1)
        #expect(keychain.storedKeys.allSatisfy { $0 == unhexed(account.masterKeyHex!) })
    }
}
