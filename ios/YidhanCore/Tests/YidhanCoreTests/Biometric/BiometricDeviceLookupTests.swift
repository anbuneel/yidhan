import Foundation
import Testing
@testable import YidhanCore

// On a real iPhone the stored item's attributes cannot be read before the Face ID
// prompt: only whether the item exists is known. The unlock screen offered Face ID only
// when the attributes read back, so on a device it never offered it (found 2026-12-15,
// by the self-check on the owner's phone: "store: stored | after: item: none").

// The fake answers presence only, as a device does, so every Face ID test now runs the
// way a phone behaves. A guard below keeps a no-prompt attribute read from returning.

@MainActor
@Suite("Face ID: offered on a device, where the item cannot be read before the prompt", .serialized)
struct BiometricDeviceLookupTests {
    static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/YidhanCore")

    @Test func aColdStartOffersFaceIDAndItUnlocks() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        #expect(harness.keychain.itemCount == 1)

        let restarted = SessionHarness(accounts: ["migrated"])
        restarted.gateway.setSignedIn(harness.store("migrated"))
        restarted.gateway.restore(.success(SignedInUser(id: harness.userId("migrated"))))
        restarted.session.attachBiometric(BiometricUnlock(keychain: harness.keychain, defaults: harness.testDefaults.defaults))
        await restarted.session.start()

        #expect(restarted.session.biometricOffer == .faceID)
        await restarted.session.autoUnlockWithBiometricsIfDue()
        #expect(restarted.session.screen == .unlocked)
    }

    @Test func autoLockAndLockNowKeepOfferingIt() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock(reason: .autoLock)
        #expect(harness.session.biometricOffer == .faceID)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        harness.session.lock()
        #expect(harness.session.biometricOffer == .faceID)
    }

    @Test func withTheSettingOffALeftoverItemIsStillDeleted() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        // The setting goes off but the delete fails, leaving the item behind.
        harness.keychain.deleteFails = true
        await harness.session.setBiometricUnlock(false)
        #expect(harness.keychain.itemCount == 1)
        harness.keychain.deleteFails = false
        harness.session.lock(reason: .autoLock)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricOffer == nil)
    }

    @Test func anotherUsersItemStillUnlocksNothing() async {
        // The pre-prompt check no longer sees the item's user id; the check after the
        // prompt (`BiometricUnlock.decide`) still refuses it.
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        let userId = harness.userId("migrated")
        let other = BiometricItemInfo(format: BiometricItemInfo.currentFormat, userId: "someone-else", keyCheckVersion: 1)
        harness.keychain.plant(key: harness.keychain.item(for: userId)!.key, info: other, for: userId.value)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func theKeychainProtocolHasNoAttributeReadBeforeThePrompt() throws {
        let source = try String(contentsOf: Self.sources.appendingPathComponent("Biometric/BiometricKeychain.swift"), encoding: .utf8)
        #expect(!source.contains("func info("))
        #expect(source.contains("func hasItem(for userId: LowercaseUUID) -> Bool"))
    }
}
