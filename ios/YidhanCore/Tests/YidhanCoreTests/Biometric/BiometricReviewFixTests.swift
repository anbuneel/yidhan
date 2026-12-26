import Foundation
import Testing
@testable import YidhanCore

// Fixes after the second review of PR 347: an offline Face ID unlock checked again
// online, failed deletes retried, the face set checked with no item, and the Keychain
// code's wipe and status mapping.

@MainActor
@Suite("Face ID: an offline unlock is checked when the network returns", .serialized)
struct BiometricOfflineRecheckTests {
    /// Enrolled, auto-locked, then the passphrase changes elsewhere (same K, version 2),
    /// and Face ID unlocks offline.
    private func staleOfflineUnlock() async -> BiometricHarness {
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        harness.base.puller.rows(harness.base.twoNotes("migrated"))
        await harness.enrolAndAutoLock("migrated")
        setVaultField(harness.store("migrated"), "keyCheckVersion", .integer(2))
        harness.gateway.reads(.network)
        await harness.session.unlockWithBiometrics()
        return harness
    }

    @Test func aStaleKeyUnlockedOfflineLocksOnTheFirstReadAndPullsNothing() async {
        let harness = await staleOfflineUnlock()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.unconfirmed != nil)
        let pulls = harness.base.puller.pullCount

        harness.gateway.reads(.answer)
        await harness.session.loadLibrary()

        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.base.puller.pullCount == pulls)
        #expect(harness.session.library.notes.isEmpty)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.unlockNoticeText == UnlockCopy.changedElsewhere)
    }

    @Test func whileStillOfflineTheLibraryPullsNothingAndSaysItIsOffline() async {
        let harness = await staleOfflineUnlock()
        await harness.session.loadLibrary()
        #expect(harness.base.puller.pullCount == 0)
        #expect(harness.session.library.state == .failed(.offline))
        #expect(harness.session.screen == .unlocked)
    }

    @Test func turningFaceIDOnAgainCannotStoreAStaleKeyUnderTheNewVersion() async {
        let harness = await staleOfflineUnlock()
        await harness.session.setBiometricUnlock(false)
        let stores = harness.keychain.storeCalls.count
        // Online now: the check runs first and finds the key stale.
        harness.gateway.reads(.answer)
        await harness.session.setBiometricUnlock(true)
        #expect(harness.keychain.storeCalls.count == stores)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func turningFaceIDOnWhileStillOfflineStoresNothing() async {
        let harness = await staleOfflineUnlock()
        await harness.session.setBiometricUnlock(false)
        let stores = harness.keychain.storeCalls.count
        await harness.session.setBiometricUnlock(true)
        #expect(harness.keychain.storeCalls.count == stores)
        #expect(harness.session.biometricSetting?.note == BiometricCopy.offline(.faceID))
        #expect(harness.keychain.confirmCount == 1) // the first enrolment only
    }

    @Test func aCurrentKeyUnlockedOfflineCarriesOnOnceTheServerAgrees() async {
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        harness.base.puller.rows(harness.base.twoNotes("migrated"))
        await harness.enrolAndAutoLock("migrated")
        harness.gateway.reads(.network)
        await harness.session.unlockWithBiometrics()
        harness.gateway.reads(.answer)
        await harness.session.loadLibrary()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.unconfirmed == nil)
        #expect(harness.session.library.notes.count == 2)
        #expect(harness.keychain.itemCount == 1)
    }

    @Test func anOnlineUnlockHasNothingToConfirm() async {
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        await harness.enrolAndAutoLock("migrated")
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.unconfirmed == nil)
    }
}

@MainActor
@Suite("Face ID: a failed delete is retried and never offered", .serialized)
struct BiometricFailedDeleteTests {
    @Test func aFailedInstallSweepRunsAgainAtTheNextLaunch() {
        let keychain = FakeBiometricKeychain()
        let defaults = BiometricTestDefaults()
        keychain.plant(key: randomKeyBytes(), info: BiometricItemInfo(format: 1, userId: "x", keyCheckVersion: 1), for: "x")
        keychain.deleteFails = true
        BiometricUnlock(keychain: keychain, defaults: defaults.defaults).sweepAfterInstall()
        #expect(!defaults.defaults.bool(forKey: BiometricUnlock.installMarkerKey))
        #expect(keychain.itemCount == 1)

        keychain.deleteFails = false
        BiometricUnlock(keychain: keychain, defaults: defaults.defaults).sweepAfterInstall()
        #expect(defaults.defaults.bool(forKey: BiometricUnlock.installMarkerKey))
        #expect(keychain.itemCount == 0)
    }

    // Lock now kept the item from 2026-12-15, so this uses the stale-key delete, which
    // Lock now's delete used to share.
    @Test func aFailedDeleteOfAStaleItemIsNeverOfferedAndIsRetried() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        setVaultField(harness.store("migrated"), "keyCheckVersion", .integer(2))
        harness.keychain.deleteFails = true
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .locked)
        #expect(harness.keychain.itemCount == 1)
        #expect(harness.session.biometricOffer == nil)
        let reads = harness.keychain.readCount
        await harness.session.unlockWithBiometrics()
        #expect(harness.keychain.readCount == reads)

        harness.keychain.deleteFails = false
        harness.session.lock(reason: .autoLock)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricOffer == nil)
    }

    @Test func aFailedDeleteOnSignOutIsNeverOfferedAndIsRetried() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.keychain.deleteFails = true
        await harness.session.signOut()
        #expect(harness.keychain.itemCount == 1)

        await harness.base.signIn("migrated")
        #expect(harness.session.biometricOffer == nil)
        harness.keychain.deleteFails = false
        harness.session.lock(reason: .autoLock)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricOffer == nil)
    }

    @Test func aFailedSignOutDeleteIsRetriedAtTheNextAttach() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.keychain.deleteFails = true
        await harness.session.signOut()
        harness.keychain.deleteFails = false
        // The next launch.
        BiometricUnlock(keychain: harness.keychain, defaults: harness.testDefaults.defaults).sweepAfterInstall()
        #expect(harness.keychain.itemCount == 0)
    }

    @Test func turningItOffWithAFailedDeleteDeletesTheItemAtTheNextOffer() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.keychain.deleteFails = true
        await harness.session.setBiometricUnlock(false)
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.keychain.itemCount == 1)

        harness.keychain.deleteFails = false
        harness.session.lock(reason: .autoLock)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricOffer == nil)
    }

    @Test func anItemLeftWithTheSettingOffIsDeletedAtTheNextLockScreen() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signIn("migrated")
        let user = harness.userId("migrated")
        // An item with no setting and no record of a failed delete: left by an older
        // build, or by a crash between the two.
        harness.keychain.plant(key: randomKeyBytes(), info: BiometricItemInfo(format: 1, userId: user.value, keyCheckVersion: 1), for: user.value)
        harness.session.lock(reason: .autoLock)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricOffer == nil)
    }

    @Test func aStaleItemWhoseDeleteFailedIsNotOfferedAgain() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        setVaultField(harness.store("migrated"), "keyCheckVersion", .integer(2))
        harness.keychain.deleteFails = true
        await harness.session.unlockWithBiometrics()
        harness.session.lock(reason: .autoLock)
        #expect(harness.session.biometricOffer == nil)
    }
}

@MainActor
@Suite("Face ID: the face set is checked with no item", .serialized)
struct BiometricNoItemFaceSetTests {
    @Test func removingEveryFaceAfterAManualLockTurnsTheSettingOffAtThePassphraseUnlock() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        harness.keychain.availabilityValue = .notEnrolled(.faceID)
        harness.keychain.state = nil
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await harness.session.biometricWorkFinished()
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.keychain.storeCalls.count == 1)
    }

    @Test func removingEveryFaceAfterAManualLockIsNoticedOnTheLockScreen() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        harness.keychain.availabilityValue = .notEnrolled(.faceID)
        harness.keychain.state = nil
        harness.session.lock(reason: .autoLock)
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.session.unlockNoticeText == BiometricCopy.changed(.faceID))
    }

    @Test func aChangedFaceSetAfterAManualLockIsNoticedOnTheLockScreen() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        harness.keychain.state = Data([9, 9, 9])
        harness.session.lock(reason: .autoLock)
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.session.unlockNoticeText == BiometricCopy.changed(.faceID))
    }

    @Test func aKeychainFailureAfterThePromptKeepsTheItemAndTheSetting() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.readFailure = -25308 // errSecInteractionNotAllowed
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.itemCount == 1)
        #expect(harness.session.biometricSetting?.isOn == true)
        #expect(harness.session.unlockNoticeText == BiometricCopy.unavailable(.faceID))
    }
}

@Suite("Face ID: the real Keychain code, by reading it", .serialized)
struct BiometricKeychainSourceTests {
    private static let source: String = {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/YidhanCore/Biometric/SystemBiometricKeychain.swift")
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }()

    /// The real file is iOS only and cannot run here. These pin what a test on a Mac can
    /// see: `K` goes to `SecItemAdd` in a reference buffer that is zeroed, never in a
    /// Swift `Data` that a wipe would only copy.
    @Test func theStoredKeyGoesInAReferenceBufferThatIsZeroed() {
        #expect(Self.source.contains("NSMutableData(length: MasterKey.byteCount)"))
        #expect(Self.source.contains("secret.resetBytes(in:"))
        #expect(!Self.source.contains("wipeInPlace"))
        #expect(!Self.source.contains("Data($0)"))
    }

    @Test func aLockedDeviceAfterThePromptIsNotAChangedFaceSet() {
        let invalidatedCase = Self.source.split(separator: "\n").first { $0.contains("case errSecItemNotFound") }
        #expect(invalidatedCase != nil)
        #expect(invalidatedCase?.contains("errSecInteractionNotAllowed") == false)
        #expect(Self.source.contains("context.interactionNotAllowed = true"))
    }

    @Test func deletesReportTheirStatus() {
        #expect(Self.source.contains("status == errSecSuccess || status == errSecItemNotFound"))
    }
}
