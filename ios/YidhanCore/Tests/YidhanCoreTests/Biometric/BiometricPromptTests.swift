import Foundation
import Testing
@testable import YidhanCore

// Face ID starts by itself on the unlock screen, and a passphrase unlock asks once to
// turn it on. Each case where it must not happen is tested beside the ones where it does.

@MainActor
@Suite("Face ID: starts by itself once per arrival", .serialized)
struct BiometricAutoPromptTests {
    @Test func aColdStartStartsFaceIDAndUnlocks() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        // A cold start with a stored session: a new AppSession over the same Keychain.
        let restarted = SessionHarness(accounts: ["migrated"])
        restarted.gateway.setSignedIn(harness.store("migrated"))
        restarted.gateway.restore(.success(SignedInUser(id: harness.userId("migrated"))))
        restarted.session.attachBiometric(BiometricUnlock(keychain: harness.keychain, defaults: harness.testDefaults.defaults))
        await restarted.session.start()
        #expect(restarted.session.screen == .locked)

        await restarted.session.autoUnlockWithBiometricsIfDue()

        #expect(restarted.session.screen == .unlocked)
        #expect(harness.keychain.readCount == 1)
    }

    @Test func autoLockStartsFaceIDAndUnlocks() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.keychain.readCount == 1)
    }

    @Test func lockNowDoesNotStartFaceIDOnTheSpotButATapWorks() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        // The app is still in front: the reader just put it away.
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.session.screen == .locked)
        #expect(harness.keychain.readCount == 0)
        #expect(harness.session.biometricOffer == .faceID)

        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
    }

    @Test func afterLockNowReturningToTheAppStartsFaceID() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.lock()
        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.keychain.readCount == 1)
    }

    @Test func aCancelledPromptStartsAgainOnlyAfterTheNextReturn() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .cancelled
        await harness.session.autoUnlockWithBiometricsIfDue()
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 1)

        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        harness.keychain.promptResult = .success
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 2)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func goingToTheBackgroundWhileUnlockedOrSignedOutMakesNothingDue() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        // Unlocked, and back before the auto-lock time: it stays unlocked, nothing starts.
        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.biometricAutoPromptDue == false)

        await harness.session.signOut()
        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        #expect(harness.session.biometricAutoPromptDue == false)
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 0)
    }

    @Test func aStaleKeyFoundAfterAnOfflineUnlockIsStillDeleted() async {
        // Lock now no longer deletes the item, so the stale-key path deletes it itself.
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        await harness.enrolAndAutoLock("migrated")
        setVaultField(harness.store("migrated"), "keyCheckVersion", .integer(2))
        harness.gateway.reads(.network)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)

        harness.gateway.reads(.answer)
        await harness.session.loadLibrary()
        #expect(harness.session.screen == .locked)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.session.unlockNoticeText == UnlockCopy.changedElsewhere)
    }

    @Test func aCancelledPromptDoesNotStartAgainButATapStillWorks() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .cancelled
        await harness.session.autoUnlockWithBiometricsIfDue()
        // The app comes back to the front, and the screen appears again.
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 1)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.biometricOffer == .faceID)

        harness.keychain.promptResult = .success
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
    }

    @Test func aFailedMatchDoesNotStartAgain() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.keychain.promptResult = .failed
        await harness.session.autoUnlockWithBiometricsIfDue()
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 1)
        #expect(harness.session.unlockNoticeText == BiometricCopy.notRecognised(.faceID))
    }

    @Test func theRecoveryKeyFormDoesNotStartFaceID() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        harness.session.useRecoveryKey()
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 0)
        #expect(harness.session.screen == .locked)
    }

    @Test func withTheSettingOffNothingStarts() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        harness.session.lock(reason: .autoLock)
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 0)
        #expect(harness.session.screen == .locked)
    }

    @Test func whileUnlockedItDoesNothing() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        await harness.session.autoUnlockWithBiometricsIfDue()
        #expect(harness.keychain.readCount == 0)
        #expect(harness.session.screen == .unlocked)
    }
}

@MainActor
@Suite("Face ID: asked once after a passphrase unlock", .serialized)
struct BiometricInviteTests {
    @Test func aPassphraseUnlockAsksAndYesTurnsItOn() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        #expect(harness.session.biometricInvite == .faceID)
        await harness.session.followUpsFinished()

        await harness.session.answerBiometricInvite(useBiometric: true)

        #expect(harness.session.biometricInvite == nil)
        #expect(harness.session.biometricInviteNote == nil)
        #expect(harness.session.biometricSetting?.isOn == true)
        #expect(harness.keychain.itemCount == 1)
        #expect(harness.keychain.confirmCount == 1)
    }

    @Test func noLeavesItOffAndItIsNeverAskedAgain() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        await harness.session.answerBiometricInvite(useBiometric: false)
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.keychain.confirmCount == 0)
        #expect(harness.keychain.itemCount == 0)

        harness.session.lock(reason: .autoLock)
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.biometricInvite == nil)
    }

    @Test func itIsNotAskedWhenTheSettingIsAlreadyOn() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.biometricInvite == nil)
    }

    @Test func turningItOnInSettingsAnswersTheQuestion() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        await harness.session.followUpsFinished()
        await harness.session.setBiometricUnlock(true)
        #expect(harness.session.biometricInvite == nil)
    }

    @Test func aFaceIDUnlockDoesNotAsk() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.biometricInvite == nil)
    }

    @Test(arguments: [
        BiometricAvailability.notEnrolled(.faceID), .noPasscode, .lockedOut(.faceID), .notAvailable,
    ])
    func itIsNotAskedWhenThePhoneCannotUseIt(_ availability: BiometricAvailability) async {
        let harness = BiometricHarness(accounts: ["migrated"])
        harness.keychain.availabilityValue = availability
        await harness.base.signInAndUnlock("migrated")
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.biometricInvite == nil)
    }

    @Test func itIsNotAskedWhileAFailedDeleteIsPending() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        // The delete keeps failing, so each retry leaves the flag set.
        harness.keychain.deleteFails = true
        harness.testDefaults.defaults.set(true, forKey: BiometricUnlock.pendingDeleteKey(for: harness.userId("migrated")))
        await harness.base.signInAndUnlock("migrated")
        #expect(harness.session.biometricInvite == nil)
    }

    @Test func aLockWhileAskingDropsTheQuestionAndItIsAskedNextTime() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        #expect(harness.session.biometricInvite == .faceID)
        harness.session.lock(reason: .autoLock)
        #expect(harness.session.biometricInvite == nil)
        // An answer that arrives after the lock does nothing.
        await harness.session.answerBiometricInvite(useBiometric: true)
        #expect(harness.keychain.confirmCount == 0)

        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.biometricInvite == .faceID)
    }

    @Test func aCancelledConfirmLeavesItOffAndSaysWhy() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        await harness.session.followUpsFinished()
        harness.keychain.confirmResult = .cancelled
        await harness.session.answerBiometricInvite(useBiometric: true)
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricInviteNote == BiometricCopy.notConfirmed(.faceID))
        harness.session.dismissBiometricInviteNote()
        #expect(harness.session.biometricInviteNote == nil)
        // Asked once, answered: not asked again.
        harness.session.lock(reason: .autoLock)
        await harness.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.biometricInvite == nil)
    }
}
