import Foundation
import Testing
@testable import YidhanCore

// While Face ID is about to start by itself, or is running from that start, the unlock
// screen shows only the Face ID button and a way to the passphrase. Before this, the full
// passphrase form drew for a moment before the prompt covered it (owner, 2026-12-15).

@MainActor
@Suite("Face ID: the unlock screen waits for it without the passphrase form", .serialized)
struct BiometricStartingScreenTests {
    @Test func aColdStartWaitsForFaceIDWithoutTheForm() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        let restarted = SessionHarness(accounts: ["migrated"])
        restarted.gateway.setSignedIn(harness.store("migrated"))
        restarted.gateway.restore(.success(SignedInUser(id: harness.userId("migrated"))))
        restarted.session.attachBiometric(BiometricUnlock(keychain: harness.keychain, defaults: harness.testDefaults.defaults))
        await restarted.session.start()

        #expect(restarted.session.screen == .locked)
        #expect(restarted.session.biometricStarting)
    }

    @Test func itStaysWhileThePromptRunsAndEndsWithTheUnlock() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        #expect(harness.session.biometricStarting)
        let gate = Gate()
        harness.keychain.gateInRead = gate
        let session = harness.session
        let starting = Task { await session.autoUnlockWithBiometricsIfDue() }
        await gate.untilArrived()
        #expect(session.biometricStarting)
        await gate.open()
        await starting.value
        #expect(session.screen == .unlocked)
        #expect(!session.biometricStarting)
    }

    @Test func aCancelledPromptShowsTheForm() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .cancelled
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.session.screen == .locked)
        #expect(!harness.session.biometricStarting)
    }

    @Test func aFailedMatchShowsTheFormAndSaysWhy() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .failed
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(!harness.session.biometricStarting)
        #expect(harness.session.unlockNoticeText != nil)
    }

    @Test func usePassphraseShowsTheFormAndFaceIDDoesNotStart() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.session.usePassphraseInsteadOfBiometric()
        #expect(!harness.session.biometricStarting)
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 0)
        // A tap on the Face ID button still works.
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
    }

    @Test func returningToTheAppAfterLockNowWaitsForFaceID() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        #expect(!harness.session.biometricStarting)
        harness.session.didEnterBackground()
        #expect(harness.session.biometricStarting)
    }

    @Test func aTappedPromptKeepsTheForm() async {
        // Only the automatic start hides the form: a tap comes from the full screen.
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        let gate = Gate()
        harness.keychain.gateInRead = gate
        let session = harness.session
        let tapped = Task { await session.unlockWithBiometrics() }
        await gate.untilArrived()
        #expect(!session.biometricStarting)
        await gate.open()
        await tapped.value
    }

    @Test func withTheSettingOffTheFormShows() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        harness.session.lock(reason: .autoLock)
        #expect(!harness.session.biometricStarting)
    }

    @Test func theRecoveryKeyFormIsNeverHidden() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.session.useRecoveryKey()
        #expect(!harness.session.biometricStarting)
    }

    @Test func aLockoutShowsTheForm() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        let wrong = "not the passphrase at all"
        for _ in 0..<UnlockCopy.maxFailedAttempts { await harness.session.unlock(passphrase: wrong) }
        #expect(harness.session.lockoutSecondsRemaining != nil)
        harness.session.didEnterBackground()
        #expect(!harness.session.biometricStarting)
    }

    @Test func whileUnlockedOrSignedOutNothingWaits() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.didEnterBackground()
        #expect(!harness.session.biometricStarting)
        await harness.session.signOut()
        harness.session.didEnterBackground()
        #expect(!harness.session.biometricStarting)
    }
}
