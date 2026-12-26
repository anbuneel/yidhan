import Foundation
import Testing
@testable import YidhanCore

// Item 106, written first: where Face ID must not unlock, store or prompt.

@MainActor
@Suite("Face ID: where it should not fire", .serialized)
struct BiometricShouldNotFireTests {
    // MARK: Stale and wrong keys

    @Test func afterAPassphraseChangeElsewhereFaceIDUnlocksNothingDeletesTheItemAndAsksForThePassphrase() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        let userId = harness.userId("migrated")
        #expect(harness.session.biometricOffer == .faceID)
        #expect(harness.keychain.item(for: userId)?.info.keyCheckVersion == 1)

        // Another device re-wrapped: same K, so the key check still verifies, and a
        // higher keyCheckVersion.
        setVaultField(harness.store("migrated"), "keyCheckVersion", .integer(2))
        await harness.session.unlockWithBiometrics()

        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.item(for: userId) == nil)
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.session.unlockNoticeText == BiometricCopy.needsPassphrase(.faceID))
        // The key read back was the right one, and it was wiped.
        let returned = try #require(harness.keychain.returnedKeys.last)
        #expect(returned.isWiped)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func aLowerServerVersionIsStaleToo() async {
        let harness = BiometricHarness(accounts: ["rewrapped"])
        await harness.enrolAndAutoLock("rewrapped")
        setVaultField(harness.store("rewrapped"), "keyCheckVersion", .integer(1))
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.itemCount == 0)
    }

    @Test func aKeyThatFailsTheKeyCheckUnlocksNothingAndIsWiped() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        let userId = harness.userId("migrated")
        let info = try #require(harness.keychain.item(for: userId)?.info)
        // Same version, wrong key: a rotation elsewhere, or a damaged item.
        harness.keychain.plant(key: randomKeyBytes(), info: info, for: userId.value)

        await harness.session.unlockWithBiometrics()

        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.item(for: userId) == nil)
        #expect(try #require(harness.keychain.returnedKeys.last).isWiped)
        #expect(harness.session.unlockNoticeText == BiometricCopy.needsPassphrase(.faceID))
    }

    @Test func offlineAKeyThatFailsTheKeyCheckOfTheCopyUnlocksNothing() async throws {
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        await harness.enrolAndAutoLock("migrated")
        let userId = harness.userId("migrated")
        let info = try #require(harness.keychain.item(for: userId)?.info)
        harness.keychain.plant(key: randomKeyBytes(), info: info, for: userId.value)
        harness.gateway.reads(.network)

        await harness.session.unlockWithBiometrics()

        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.item(for: userId) == nil)
        #expect(try #require(harness.keychain.returnedKeys.last).isWiped)
    }

    // MARK: Another user

    @Test func faceIDStoredForUserAUnlocksNothingForUserBAndBNeverSeesItsPrompt() async throws {
        let harness = BiometricHarness(accounts: ["migrated", "migrated-other-user"])
        await harness.enrol("migrated")
        let userA = harness.userId("migrated")
        let userB = harness.userId("migrated-other-user")
        let itemA = try #require(harness.keychain.item(for: userA))

        await harness.session.signOut()
        // Sign-out deletes every item. Put A's back, as a failed delete would leave it,
        // and turn B's setting on, so only the user id keeps them apart.
        harness.keychain.plant(key: itemA.key, info: itemA.info, for: userA.value)
        harness.testDefaults.defaults.set(Data([1, 2, 3]), forKey: BiometricUnlock.settingKey(for: userB))

        await harness.base.signIn("migrated-other-user")
        #expect(harness.session.screen == .locked)
        #expect(harness.session.biometricOffer == nil)
        await harness.session.unlockWithBiometrics()
        #expect(harness.keychain.readCount == 0)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func aItemFiledUnderUserBUnlocksNothingAndIsDeleted() async throws {
        // Before the prompt only the item's presence is known (a device returns no
        // attributes), so it is offered. The check after the prompt refuses it.
        let harness = BiometricHarness(accounts: ["migrated", "migrated-other-user"])
        await harness.enrol("migrated")
        let userA = harness.userId("migrated")
        let userB = harness.userId("migrated-other-user")
        let itemA = try #require(harness.keychain.item(for: userA))
        await harness.session.signOut()
        // A's key and info, filed under B's account.
        harness.keychain.plant(key: itemA.key, info: itemA.info, for: userB.value)
        harness.testDefaults.defaults.set(Data([1, 2, 3]), forKey: BiometricUnlock.settingKey(for: userB))

        await harness.base.signIn("migrated-other-user")
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.keychain.item(for: userB) == nil)
    }

    @Test func userAsKeyNeverPassesUserBsDecision() throws {
        let a = Fixtures.web.vault.account("migrated")
        let b = Fixtures.web.vault.account("migrated-other-user")
        let keysA = a.masterKey
        let userA = try #require(LowercaseUUID(a.userId))
        let userB = try #require(LowercaseUUID(b.userId))
        let infoA = BiometricItemInfo(format: 1, userId: userA.value, keyCheckVersion: 1)
        let freshB = AccountMetadata(userId: userB, metadata: b.metadata)
        // A's info presented for B.
        #expect(BiometricUnlock.decide(keys: keysA, userId: userB, info: infoA, account: freshB) == .keyCheckFailed)
        // B's info, A's key.
        let infoB = BiometricItemInfo(format: 1, userId: userB.value, keyCheckVersion: 1)
        #expect(BiometricUnlock.decide(keys: keysA, userId: userB, info: infoB, account: freshB) == .keyCheckFailed)
    }

    // MARK: The setting off

    @Test func withTheSettingOffNothingIsEverWrittenToTheKeychainOnAnyPath() async {
        let harness = BiometricHarness(accounts: ["migrated", "unmigrated", "migrated-other-user"])
        let session = harness.session
        await harness.base.signIn("migrated")
        await session.unlock(passphrase: harness.base.account("migrated").wrongPassphrase)
        await session.unlockWithBiometrics()
        await session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        await session.loadLibrary()
        session.didEnterBackground()
        harness.base.clock.advance(by: .seconds(2 * 60 * 60))
        session.didBecomeActive()
        #expect(session.screen == .locked)
        await session.unlockWithBiometrics()
        await session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await session.biometricWorkFinished()
        session.lock()
        await session.signOut()
        // An account that migrates on unlock: the follow-up writes, the Keychain does not.
        await harness.base.signInAndUnlock("unmigrated")
        await session.followUpsFinished()
        await session.biometricWorkFinished()
        await session.signOut()
        await harness.base.signIn("migrated-other-user")
        await session.unlockWithBiometrics()

        #expect(harness.keychain.storeCalls.isEmpty)
        #expect(harness.keychain.readCount == 0)
        #expect(harness.keychain.confirmCount == 0)
        #expect(harness.keychain.itemCount == 0)
        #expect(session.biometricOffer == nil)
    }

    @Test func turningItOffDeletesTheItemAndStopsAnyLaterStore() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        #expect(harness.keychain.itemCount == 1)
        await harness.session.setBiometricUnlock(false)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricSetting?.isOn == false)
        let stores = harness.keychain.storeCalls.count

        harness.session.lock(reason: .autoLock)
        await harness.base.session.unlock(passphrase: harness.base.account("migrated").rightPassphrase)
        await harness.session.biometricWorkFinished()
        #expect(harness.keychain.storeCalls.count == stores)
        #expect(harness.keychain.itemCount == 0)
    }

    // MARK: Late results

    @Test(arguments: ["lock", "sign-out", "sign-in-as-other"])
    func aFaceIDResultArrivingAfterALockSignOutOrNewSignInIsDroppedAndWiped(what: String) async throws {
        let harness = BiometricHarness(accounts: ["migrated", "migrated-other-user"])
        await harness.enrolAndAutoLock("migrated")
        let gate = Gate()
        harness.keychain.gateInRead = gate

        let unlocking = Task { await harness.session.unlockWithBiometrics() }
        await gate.untilArrived()
        switch what {
        case "lock":
            harness.session.lock()
        case "sign-out":
            await harness.session.signOut()
        default:
            await harness.session.signOut()
            await harness.base.signIn("migrated-other-user")
        }
        await gate.open()
        await unlocking.value

        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.screen != .unlocked)
        let returned = harness.keychain.returnedKeys
        // The key was read before the lock landed: a late result, not an empty read.
        #expect(returned.count == 1)
        let allWiped = returned.allSatisfy { $0.isWiped }
        #expect(allWiped)
    }

    @Test func aResultArrivingDuringTheFreshReadAfterALockIsDroppedAndWiped() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        let gate = Gate()
        harness.gateway.gateBeforeRead = gate
        let unlocking = Task { await harness.session.unlockWithBiometrics() }
        await gate.untilArrived()
        harness.session.lock(reason: .autoLock)
        await gate.open()
        await unlocking.value
        #expect(harness.session.keyHolder.isEmpty)
        #expect(try #require(harness.keychain.returnedKeys.last).isWiped)
    }

    @Test func turningItOnDuringALockStoresNothing() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.base.signInAndUnlock("migrated")
        await harness.session.followUpsFinished()
        let gate = Gate()
        harness.keychain.gateInConfirm = gate
        let turningOn = Task { await harness.session.setBiometricUnlock(true) }
        await gate.untilArrived()
        harness.session.lock()
        await gate.open()
        await turningOn.value
        #expect(harness.keychain.storeCalls.isEmpty)
        #expect(harness.session.biometricSetting?.isOn == false)
    }

    // MARK: Deletion

    @Test func lockNowAndAutoLockKeepTheItemAndSignOutDeletesIt() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        let userId = harness.userId("migrated")
        await harness.enrol("migrated")
        #expect(harness.keychain.item(for: userId) != nil)

        harness.session.lock(reason: .autoLock)
        #expect(harness.keychain.item(for: userId) != nil)
        #expect(harness.session.biometricOffer == .faceID)

        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        // Lock now keeps it too (`DECISIONS.md`, 2026-12-15): the next unlock is a glance.
        harness.session.lock()
        #expect(harness.keychain.item(for: userId) != nil)
        #expect(harness.session.biometricOffer == .faceID)
        #expect(harness.session.keyHolder.isEmpty)

        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        await harness.session.signOut()
        #expect(harness.keychain.itemCount == 0)
    }

    @Test func autoLockThroughTheBackgroundKeepsTheItem() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrol("migrated")
        harness.session.didEnterBackground()
        harness.base.clock.advance(by: .seconds(2 * 60 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .locked)
        #expect(harness.keychain.itemCount == 1)
        #expect(harness.session.biometricOffer == .faceID)
    }

    @Test func theFirstLaunchAfterAnInstallLeavesNoItem() async {
        let harness = BiometricHarness(accounts: ["migrated"], installed: false)
        #expect(harness.keychain.deleteAllCount == 1)
        #expect(harness.testDefaults.defaults.bool(forKey: BiometricUnlock.installMarkerKey))

        // A second launch on the same install sweeps nothing.
        let keychain = harness.keychain
        keychain.plant(key: randomKeyBytes(), info: BiometricItemInfo(format: 1, userId: "x", keyCheckVersion: 1), for: "x")
        BiometricUnlock(keychain: keychain, defaults: harness.testDefaults.defaults).sweepAfterInstall()
        #expect(keychain.itemCount == 1)
    }

    @Test func aLeftoverItemFromAnEarlierInstallIsGoneBeforeTheFirstOffer() async throws {
        let base = SessionHarness(accounts: ["migrated"])
        let keychain = FakeBiometricKeychain()
        let defaults = BiometricTestDefaults()
        let userId = try #require(base.stores["migrated"]?.userId)
        let account = Fixtures.web.vault.account("migrated")
        keychain.plant(key: account.masterKey.bytes, info: BiometricItemInfo(format: 1, userId: userId.value, keyCheckVersion: 1), for: userId.value)
        // The setting value is in UserDefaults too, which an uninstall clears; set it as
        // if it had survived, so only the sweep stands between the item and the offer.
        defaults.defaults.set(Data([1, 2, 3]), forKey: BiometricUnlock.settingKey(for: userId))
        base.session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))
        await base.signIn("migrated")
        #expect(keychain.itemCount == 0)
        #expect(base.session.biometricOffer == nil)
    }

    // MARK: Unmigrated accounts

    @Test func anItemWithNoVersionNeverUnlocksOnlineOrOffline() async throws {
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        await harness.enrolAndAutoLock("migrated")
        let userId = harness.userId("migrated")
        let item = try #require(harness.keychain.item(for: userId))
        var info = item.info
        info.keyCheckVersion = nil
        for reads in [FakeAuthGateway.ReadBehaviour.answer, .network] {
            harness.keychain.plant(key: item.key, info: info, for: userId.value)
            harness.gateway.reads(reads)
            harness.session.lock(reason: .autoLock)
            #expect(harness.session.biometricOffer == .faceID)
            await harness.session.unlockWithBiometrics()
            #expect(harness.session.keyHolder.isEmpty, "\(reads)")
            #expect(harness.keychain.item(for: userId) == nil, "\(reads)")
        }
    }

    @Test func turningItOnForAnUnmigratedAccountStoresNothingAndSaysWhy() async {
        // A legacy account whose migration does not run: the gateway cannot write.
        let harness = BiometricHarness(accounts: ["unmigrated"])
        await harness.base.signInAndUnlock("unmigrated")
        await harness.session.followUpsFinished()
        await harness.session.setBiometricUnlock(true)
        #expect(harness.keychain.storeCalls.isEmpty)
        #expect(harness.session.biometricSetting?.isOn == false)
        #expect(harness.session.biometricSetting?.note == BiometricCopy.needsMigration(.faceID))
        #expect(harness.session.screen == .unlocked)
    }

    // MARK: Nothing else touched

    @Test func turningItOnLeavesTheLibraryAndTheHeldKeyAlone() async throws {
        let harness = BiometricHarness(accounts: ["migrated"])
        let account = harness.base.account("migrated")
        harness.base.puller.rows(harness.base.twoNotes("migrated"))
        await harness.base.signInAndUnlock("migrated")
        let keys = try #require(harness.session.keyHolder.keys)
        await harness.session.loadLibrary()
        let before = harness.session.library.notes
        #expect(before.count == 2)
        let reads = harness.gateway.readCount

        await harness.session.setBiometricUnlock(true)
        await harness.session.setBiometricUnlock(false)
        await harness.session.setBiometricUnlock(true)

        #expect(harness.session.library.notes == before)
        #expect(harness.session.keyHolder.keys === keys)
        #expect(!keys.isWiped)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.gateway.allWrites.isEmpty)
        // Two fresh reads, one per turn-on. No pull.
        #expect(harness.gateway.readCount == reads + 2)
        #expect(hex(keys) == hex(account.masterKey))
    }

    @Test func theFaceIDPromptNeverOpensOnItsOwn() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        // A cold start with a stored session: the same AppSession type, a new instance.
        let restarted = SessionHarness(accounts: ["migrated"])
        restarted.gateway.setSignedIn(harness.store("migrated"))
        restarted.gateway.restore(.success(SignedInUser(id: harness.userId("migrated"))))
        restarted.session.attachBiometric(BiometricUnlock(keychain: harness.keychain, defaults: harness.testDefaults.defaults))
        await restarted.session.start()
        restarted.session.didEnterBackground()
        restarted.session.didBecomeActive()

        #expect(restarted.session.screen == .locked)
        #expect(restarted.session.biometricOffer == .faceID)
        #expect(harness.keychain.readCount == 0)
        #expect(harness.keychain.confirmCount == 1) // the enrolment, earlier
    }

    @Test func noFaceIDOutcomeCountsTowardThePassphraseLockout() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        await harness.enrolAndAutoLock("migrated")
        await harness.session.unlock(passphrase: harness.base.account("migrated").wrongPassphrase)
        let afterOne = harness.session.unlockNoticeText
        for result in [BiometricPromptResult.cancelled, .failed, .cancelled, .failed, .cancelled] {
            harness.keychain.promptResult = result
            await harness.session.unlockWithBiometrics()
        }
        #expect(harness.session.lockoutSecondsRemaining == nil)
        await harness.session.unlock(passphrase: harness.base.account("migrated").wrongPassphrase)
        // Still the second wrong passphrase: four left after one, three after two.
        #expect(afterOne == UnlockCopy.wrongPassphrase(attemptsRemaining: 4))
        #expect(harness.session.unlockNoticeText == UnlockCopy.wrongPassphrase(attemptsRemaining: 3))
    }
}
