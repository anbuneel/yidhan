import Foundation
import Testing
@testable import YidhanCore

// Item 106: turning Face ID on, unlocking with it, and each way it falls back.

@MainActor
@Suite("Face ID: turning it on", .serialized)
struct BiometricEnrolmentTests {
    @Test func turningItOnStoresKWithTheVaultsVersionAndKeyCheck() async throws {
        let harness = BiometricHarness(accounts: ["rewrapped"])
        #expect(harness.session.biometricSetting?.isOn == false)
        await harness.enrol("rewrapped")
        let userId = harness.userId("rewrapped")

        #expect(harness.session.biometricSetting == BiometricSettingState(kind: .faceID, isOn: true))
        #expect(harness.keychain.confirmCount == 1)
        let item = try #require(harness.keychain.item(for: userId))
        #expect(item.key == harness.base.account("rewrapped").masterKey.bytes)
        guard case .valid(let vault) = VaultMetadata.read(harness.store("rewrapped").metadata["vault"]) else {
            Issue.record("no vault")
            return
        }
        #expect(item.info == BiometricItemInfo(format: 1, userId: userId.value, keyCheckVersion: 2, keyCheck: vault.keyCheck, keyCheckIv: vault.keyCheckIv))
        #expect(harness.biometric.isOn(for: userId))
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test(arguments: [
        (BiometricAvailability.noPasscode, BiometricCopy.noPasscode),
        (.notEnrolled(.faceID), BiometricCopy.notEnrolled(.faceID)),
        (.lockedOut(.faceID), BiometricCopy.settingLockedOut(.faceID)),
        (.notAvailable, BiometricCopy.notAvailable),
    ])
    func aDeviceThatCannotUseItLeavesItOffAndSaysWhy(availability: BiometricAvailability, note: String) async {
        let harness = BiometricHarness(accounts: ["migrated"])
        harness.keychain.availabilityValue = availability
        await harness.enrol("migrated")
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.session.biometricSetting?.note == note)
        #expect(harness.keychain.confirmCount == 0)
        #expect(harness.keychain.storeCalls.isEmpty)
    }

    @Test(arguments: [
        (BiometricPromptResult.cancelled, BiometricCopy.notConfirmed(.faceID)),
        (.failed, BiometricCopy.notConfirmed(.faceID)),
        (.lockedOut, BiometricCopy.settingLockedOut(.faceID)),
        (.notAvailable, BiometricCopy.notAvailable),
        (.noPasscode, BiometricCopy.noPasscode),
    ])
    func aPromptThatDoesNotPassLeavesItOff(result: BiometricPromptResult, note: String) async {
        let harness = BiometricHarness(accounts: ["migrated"])
        harness.keychain.confirmResult = result
        await harness.enrol("migrated")
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.session.biometricSetting?.note == note)
        #expect(harness.keychain.storeCalls.isEmpty)
        #expect(harness.keychain.itemCount == 0)
    }

    @Test func aKeychainErrorLeavesItOffWithNoItem() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        harness.keychain.storeFailure = -25291
        await harness.enrol("migrated")
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.session.biometricSetting?.note == BiometricCopy.failed(.faceID))
        #expect(harness.keychain.itemCount == 0)
        #expect(!harness.biometric.isOn(for: harness.userId("migrated")))
    }

    @Test func offlineItStaysOff() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        harness.gateway.reads(.network)
        await harness.session.setBiometricUnlock(true)
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.session.biometricSetting?.note == BiometricCopy.offline(.faceID))
        #expect(harness.keychain.storeCalls.isEmpty)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func aKeyThatNoLongerMatchesTheServerIsNotStored() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        // Another device rotated the key while this one was unlocked: the fresh key check
        // no longer opens with the held key.
        let rotated = try KeyCheck.create(keys: try MasterKey(bytes: randomKeyBytes()), userId: harness.userId("migrated"))
        setVaultField(harness.store("migrated"), "keyCheck", .string(rotated.keyCheck))
        setVaultField(harness.store("migrated"), "keyCheckIv", .string(rotated.keyCheckIv))
        await harness.session.setBiometricUnlock(true)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricSetting?.isOn == false)
    }

    @Test func aSessionRefusedDuringTurnOnLandsOnSignInWithNothingStored() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        harness.gateway.reads(.rejectSession)
        await harness.session.setBiometricUnlock(true)
        #expect(harness.session.screen == .signIn)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func itCannotBeTurnedOnWhileLocked() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signIn("migrated")
        await harness.session.setBiometricUnlock(true)
        #expect(harness.keychain.confirmCount == 0)
        #expect(harness.keychain.storeCalls.isEmpty)
    }

    @Test func theLabelsFollowTheDevicesKind() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        harness.keychain.availabilityValue = .available(.touchID)
        await harness.enrolAndAutoLock("migrated")
        #expect(harness.session.biometricOffer == .touchID)
        #expect(harness.session.biometricSetting?.kind == .touchID)
        #expect(BiometricCopy.unlockButton(.touchID) == "Unlock with Touch ID")
    }
}

@MainActor
@Suite("Face ID: unlocking", .serialized)
struct BiometricUnlockTests {
    @Test func faceIDUnlocksWithTheStoredKeyAfterAFreshReadAndWritesNothing() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        let reads = harness.gateway.readCount
        let stores = harness.keychain.storeCalls.count

        await harness.session.unlockWithBiometrics()

        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys.map(hex) == hex(harness.base.account("migrated").masterKey))
        #expect(harness.session.keyHolder.userId == harness.userId("migrated"))
        // One fresh read; no follow-up, no store, no write.
        #expect(harness.gateway.readCount == reads + 1)
        await harness.session.followUpsFinished()
        await harness.session.biometricWorkFinished()
        #expect(harness.session.followUp == nil)
        #expect(harness.keychain.storeCalls.count == stores)
        #expect(harness.gateway.allWrites.isEmpty)
        #expect(harness.session.biometricOffer == nil)
    }

    @Test func offlineTheStoredKeyCheckAloneDecides() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.gateway.reads(.network)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.keychain.itemCount == 1)
    }

    @Test func aServerErrorUnlocksNothingAndKeepsTheItem() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.store("migrated").beforeRead { _, _, _ in throw FakeStoreError(reason: "server error") }
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.itemCount == 1)
        #expect(harness.session.unlockNoticeText == UnlockCopy.generic)
        #expect(try #require(harness.keychain.returnedKeys.last).isWiped)
    }

    @Test func aSessionRefusedDuringTheReadLandsOnSignInAndWipesTheKey() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.gateway.reads(.rejectSession)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .signIn)
        #expect(harness.keychain.itemCount == 0)
        #expect(try #require(harness.keychain.returnedKeys.last).isWiped)
    }

    @Test func aCancelledPromptSaysNothingAndKeepsTheOffer() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .cancelled
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .locked)
        #expect(harness.session.unlockNotice == nil)
        #expect(harness.session.biometricOffer == .faceID)
        #expect(harness.session.isWorking == false)
        #expect(harness.keychain.itemCount == 1)
    }

    @Test func aFailedMatchFallsBackToThePassphraseAndKeepsTheOffer() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .failed
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.unlockNoticeText == BiometricCopy.notRecognised(.faceID))
        #expect(harness.session.biometricOffer == .faceID)
        // The passphrase still works.
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func aLockedOutBiometricFallsBackAndRemovesTheOffer() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .lockedOut
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.unlockNoticeText == BiometricCopy.lockedOut(.faceID))
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.keychain.itemCount == 1)
        #expect(harness.biometric.isOn(for: harness.userId("migrated")))
    }

    @Test func anItemThatNoLongerOpensTurnsTheSettingOff() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.invalidated = true
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.unlockNoticeText == BiometricCopy.changed(.faceID))
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.keychain.itemCount == 0)
        #expect(!harness.biometric.isOn(for: harness.userId("migrated")))
    }

    @Test func aChangedBiometricSetIsNoticedOnTheLockScreenAndTurnsTheSettingOff() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        // A face was added while unlocked.
        harness.keychain.state = Data([9, 9, 9])
        harness.session.lock(reason: .autoLock)
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.session.unlockNoticeText == BiometricCopy.changed(.faceID))
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricSetting?.isOn == false)
        // The next passphrase unlock stores nothing: the setting is off.
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await harness.session.biometricWorkFinished()
        #expect(harness.keychain.itemCount == 0)
    }

    @Test func aChangedBiometricSetAfterAManualLockStopsTheNextStore() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        harness.keychain.state = Data([9, 9, 9])
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await harness.session.biometricWorkFinished()
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricSetting?.isOn == false)
    }

    @Test func removingEveryFaceTurnsTheSettingOff() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.keychain.availabilityValue = .notEnrolled(.faceID)
        harness.keychain.state = nil
        harness.session.lock(reason: .autoLock)
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricSetting?.isOn == false)
    }

    @Test func aPassphraseUnlockReplacesAStaleItemWithTheCurrentVersion() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        let userId = harness.userId("migrated")
        setVaultField(harness.store("migrated"), "keyCheckVersion", .integer(2))
        await harness.session.unlockWithBiometrics()
        #expect(harness.keychain.item(for: userId) == nil)

        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await harness.session.followUpsFinished()
        await harness.session.biometricWorkFinished()
        #expect(harness.keychain.item(for: userId)?.info.keyCheckVersion == 2)

        harness.session.lock(reason: .autoLock)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
    }

    @Test func theRecoveryKeyFormDoesNotOfferFaceID() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.session.useRecoveryKey()
        await harness.session.unlockWithBiometrics()
        #expect(harness.keychain.readCount == 0)
    }

    @Test func aSecondTapWhileOneIsRunningDoesNothing() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        let gate = Gate()
        harness.keychain.gateInRead = gate
        let first = Task { await harness.session.unlockWithBiometrics() }
        await gate.untilArrived()
        await harness.session.unlockWithBiometrics()
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await gate.open()
        await first.value
        #expect(harness.keychain.readCount == 1)
        #expect(harness.session.screen == .unlocked)
    }
}

@Suite("Face ID: the restore decision", .serialized)
struct BiometricDecisionTests {
    private let account = Fixtures.web.vault.account("migrated")
    private var userId: LowercaseUUID { LowercaseUUID(account.userId)! }

    private func info(version: Int?) -> BiometricItemInfo {
        guard case .valid(let vault) = VaultMetadata.read(account.metadata["vault"]) else { fatalError() }
        return BiometricItemInfo(format: 1, userId: userId.value, keyCheckVersion: version, keyCheck: vault.keyCheck, keyCheckIv: vault.keyCheckIv)
    }

    private func fresh(version: Int) -> AccountMetadata {
        var metadata = account.metadata
        guard case .object(var vault)? = metadata["vault"] else { fatalError() }
        vault["keyCheckVersion"] = .integer(version)
        metadata["vault"] = .object(vault)
        return AccountMetadata(userId: userId, metadata: metadata)
    }

    @Test func theSameVersionAndAVerifyingKeyUnlock() {
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: info(version: 1), fresh: fresh(version: 1)) == .unlock)
    }

    @Test func aDifferentVersionIsStaleEvenThoughTheKeyStillVerifies() {
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: info(version: 1), fresh: fresh(version: 2)) == .stale)
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: info(version: 3), fresh: fresh(version: 2)) == .stale)
    }

    @Test func noStoredVersionIsStaleOnlineAndOffline() {
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: info(version: nil), fresh: fresh(version: 1)) == .stale)
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: info(version: nil), fresh: nil) == .stale)
    }

    @Test func aServerAccountWithNoVaultIsStale() {
        let legacy = Fixtures.web.vault.account("unmigrated")
        let fresh = AccountMetadata(userId: userId, metadata: legacy.metadata)
        // The legacy key check opens with this key, but there is no version to compare.
        #expect(BiometricUnlock.decide(keys: legacy.masterKey, userId: userId, info: info(version: 1), fresh: fresh) == .stale)
    }

    @Test func offlineTheStoredKeyCheckDecides() throws {
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: info(version: 1), fresh: nil) == .unlock)
        let wrong = try MasterKey(bytes: randomKeyBytes())
        #expect(BiometricUnlock.decide(keys: wrong, userId: userId, info: info(version: 1), fresh: nil) == .keyCheckFailed)
        var noCheck = info(version: 1)
        noCheck.keyCheck = nil
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: noCheck, fresh: nil) == .keyCheckFailed)
    }

    @Test func aWipedKeyNeverUnlocks() throws {
        let keys = try account.masterKey.copy()
        keys.wipe()
        #expect(BiometricUnlock.decide(keys: keys, userId: userId, info: info(version: 1), fresh: fresh(version: 1)) == .keyCheckFailed)
        #expect(BiometricUnlock.decide(keys: keys, userId: userId, info: info(version: 1), fresh: nil) == .keyCheckFailed)
    }

    @Test func anItemInfoForAnotherUserNeverUnlocksEvenWithAVerifyingKey() {
        var other = info(version: 1)
        other.userId = "0a0b0c0d-1111-4222-8333-44445555ffff"
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: other, fresh: fresh(version: 1)) == .keyCheckFailed)
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: other, fresh: nil) == .keyCheckFailed)
    }

    @Test func anUnknownItemFormatNeverUnlocks() {
        var future = info(version: 1)
        future.format = 2
        #expect(BiometricUnlock.decide(keys: account.masterKey, userId: userId, info: future, fresh: fresh(version: 1)) == .keyCheckFailed)
    }

    @Test func theItemInfoHoldsNoSecret() throws {
        let encoded = try JSONEncoder().encode(info(version: 1))
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(object.keys) == ["format", "userId", "keyCheckVersion", "keyCheck", "keyCheckIv"])
    }
}

@Suite("Face ID: the real Keychain stays out of tests", .serialized)
struct BiometricSourceTests {
    private static let biometricFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // …/Tests/YidhanCoreTests/Biometric
        .deletingLastPathComponent() // …/Tests/YidhanCoreTests
        .deletingLastPathComponent() // …/Tests
        .deletingLastPathComponent() // …/YidhanCore
        .appendingPathComponent("Sources/YidhanCore/Biometric")

    @Test func onlyTheIOSOnlyFileTouchesTheKeychainAndItsAttributesAreTheRightOnes() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Self.biometricFolder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(files.count >= 4)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let touchesKeychain = source.contains("SecItem") || source.contains("LAContext")
            if file.lastPathComponent == "SystemBiometricKeychain.swift" {
                let firstCode = source.split(separator: "\n").first { !$0.hasPrefix("//") }
                #expect(firstCode == "#if os(iOS)")
                #expect(source.contains("kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly"))
                #expect(source.contains(".biometryCurrentSet"))
                #expect(source.contains("query[kSecAttrSynchronizable as String] = kCFBooleanFalse"))
                for weaker in ["kSecAttrAccessibleAfterFirstUnlock", "kSecAttrAccessibleAlways", ".userPresence", ".biometryAny", "kSecAttrSynchronizableAny", "UserDefaults."] {
                    #expect(!source.contains(weaker), "uses \(weaker)")
                }
            } else {
                #expect(!touchesKeychain, "\(file.lastPathComponent) touches the Keychain")
            }
        }
    }
}
