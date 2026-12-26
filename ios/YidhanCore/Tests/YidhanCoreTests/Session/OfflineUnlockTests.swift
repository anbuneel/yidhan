import Foundation
import Testing
@testable import YidhanCore

// Unlocking without a connection, from the copy of the key records on this phone
// (`client-contract.md`, "The copy of the key records"). The same cases as Android's
// `OfflineUnlockTest.kt`. Where it must not open the notes, or stay open, comes first.

private let recovery = VaultVectors.recoveryAccountName
private var newPassphrase: String { Fixtures.web.vault.procedure("recovery-reset").newPassphrase! }
private var recoveryKeyText: String { Fixtures.web.vault.procedure("recovery-reset").recoveryKey }

@MainActor
extension BiometricHarness {
    var keyRecords: FakeKeyRecordStorage { base.keyRecords! }
    var notice: String? { session.unlockNoticeText }

    func enter(_ passphrase: String) async {
        await session.unlock(passphrase: passphrase)
        await settled()
    }

    func settled() async {
        await session.followUpsFinished()
        await session.biometricWorkFinished()
    }

    /// Signed in and unlocked with a connection, then the app is ended and started again
    /// without one.
    static func offlineLaunch(_ name: String = "migrated", faceID: Bool = false) async -> BiometricHarness {
        let first = BiometricHarness(accounts: [name, "migrated-other-user"], keyRecords: FakeKeyRecordStorage())
        if faceID { await first.enrol(name) } else { await first.base.signInAndUnlock(name) }
        #expect(first.session.screen == .unlocked)
        await first.settled()
        first.gateway.reads(.network)
        let harness = BiometricHarness(relaunching: first, as: name)
        await harness.session.start()
        return harness
    }

    /// Unlocked from the copy.
    static func offlineUnlock(_ name: String = "migrated") async -> BiometricHarness {
        let harness = await offlineLaunch(name)
        await harness.enter(harness.base.account(name).rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        return harness
    }

    /// What another device does: the same `K`, wrapped again under a new passphrase.
    func changePassphraseElsewhere() async throws {
        let store = store(recovery)
        let account = try await store.readAccount()
        let pending = try #require(try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: account, reader: store).pending)
        try await pending.setPassphrase(newPassphrase, store: store).wipe()
    }

    func until(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
}

@MainActor
@Suite("Unlock without a connection: the passphrase or the key changed elsewhere", .serialized)
struct OfflineUnlockChangedTests {
    @Test func aPassphraseChangedOnAnotherDeviceLocksAtFirstContactBeforeAnythingIsSent() async throws {
        let harness = await BiometricHarness.offlineUnlock(recovery)
        let old = harness.base.account(recovery).rightPassphrase
        try await harness.changePassphraseElsewhere()
        harness.gateway.reads(.answer)
        harness.gateway.calls = []

        await #expect(throws: CancellationError.self) { try await harness.gateway.request() }
        #expect(harness.gateway.calls == ["read"])
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.notice == UnlockCopy.changedElsewhere)
        #expect(harness.keyRecords.stored == nil)

        // The old one opens nothing, with a connection or without.
        await harness.enter(old)
        #expect(harness.session.screen == .locked)
        harness.gateway.reads(.network)
        await harness.enter(old)
        #expect(harness.session.screen == .locked)
        harness.gateway.reads(.answer)
        await harness.enter(newPassphrase)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func theWordsOnScreenAreSavedWhileTheKeyStillWorks() async throws {
        let harness = await BiometricHarness.offlineUnlock(recovery)
        let keys = try #require(harness.session.keyHolder.keys)
        var saved = 0
        let observation = harness.session.keyHolder.observeWillClear {
            #expect(!keys.isWiped)
            saved += 1
        }
        defer { observation.cancel() }
        try await harness.changePassphraseElsewhere()
        harness.gateway.reads(.answer)
        try? await harness.gateway.request()
        #expect(saved == 1)
        #expect(keys.isWiped)
    }

    @Test(arguments: ["another generation", "another wrap", "another key", "a newer vault", "no vault", "nothing"])
    func eachWayTheRecordsCanChangeLocksAndDeletesTheCopyAndTheFaceIDKey(change: String) async {
        let harness = await BiometricHarness.offlineLaunch(faceID: true)
        await harness.enter(harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.keychain.itemCount == 1)
        let store = harness.store("migrated")
        switch change {
        case "another generation": setVaultField(store, "keyCheckVersion", .integer(2))
        case "another wrap": setVaultField(store, "wrappedKey", .string(Data(count: 80).base64EncodedString()))
        case "another key": setVaultField(store, "keyCheck", .string(Data(count: 40).base64EncodedString()))
        case "a newer vault": setVaultField(store, "version", .integer(2))
        case "no vault": store.metadata["vault"] = nil
        default: store.metadata = [:]
        }
        harness.gateway.reads(.answer)
        try? await harness.gateway.request()
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keyRecords.stored == nil)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.notice == UnlockCopy.changedElsewhere)
    }

    @Test func aSessionTheServerRefusesAtFirstContactEndsItAndLeavesNoCopyNoKeyAndNoNote() async {
        let harness = await BiometricHarness.offlineLaunch(faceID: true)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        harness.gateway.reads(.rejectSession)
        await #expect(throws: CancellationError.self) { try await harness.gateway.request() }
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keyRecords.stored == nil)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.notice == nil)
        #expect(harness.session.signInError == nil)
    }

    @Test(arguments: [FakeAuthGateway.ReadBehaviour.network, .serverError, .keyNotInTable, .cancelled])
    func whileTheServerCannotBeAskedNothingGoesOutAndTheNotesStayOpen(behaviour: FakeAuthGateway.ReadBehaviour) async {
        let harness = await BiometricHarness.offlineUnlock()
        harness.gateway.reads(behaviour)
        harness.gateway.calls = []
        for _ in 0..<2 { await #expect(throws: (any Error).self) { try await harness.gateway.request() } }
        // Each asks again, and neither is sent.
        #expect(harness.gateway.calls == ["read", "read"])
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.unconfirmed != nil)
        harness.gateway.reads(.answer)
        await #expect(throws: Never.self) { try await harness.gateway.request() }
    }

    @Test func anUnchangedAccountGoesOnAndIsAskedAboutOnce() async throws {
        let harness = await BiometricHarness.offlineUnlock()
        let keys = harness.session.keyHolder.keys
        harness.gateway.reads(.answer)
        harness.gateway.calls = []
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { try await harness.gateway.request() } }
            try await group.waitForAll()
        }
        try await harness.gateway.request()
        #expect(harness.gateway.calls == ["read"] + Array(repeating: "request", count: 6))
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys === keys)
        #expect(harness.keyRecords.stored != nil)
    }

    @Test func anAnswerAboutAnEarlierUnlockDoesNotVouchForALaterOne() async throws {
        let harness = await BiometricHarness.offlineUnlock(recovery)
        let gate = Gate()
        harness.gateway.reads(.answer)
        harness.gateway.gateAfterRead = gate
        let first = Task { try await harness.gateway.request("first") }
        await gate.untilArrived()
        harness.session.lock()
        // The waiting request is told at once, not when the read ends.
        await #expect(throws: CancellationError.self) { try await first.value }
        harness.gateway.gateAfterRead = nil
        harness.gateway.reads(.network)
        await harness.enter(harness.base.account(recovery).rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        await gate.open()
        for _ in 0..<50 { await Task.yield() }
        // Still not asked about.
        #expect(harness.session.unconfirmed != nil)
        await #expect(throws: URLError.self) { try await harness.gateway.request("second") }
        #expect(!harness.gateway.calls.contains("first") && !harness.gateway.calls.contains("second"))
    }

    @Test func aCancelledRequestStopsWaitingAndTheOthersDoNot() async throws {
        let harness = await BiometricHarness.offlineUnlock()
        let gate = Gate()
        harness.gateway.reads(.answer)
        harness.gateway.gateAfterRead = gate
        let first = Task { try await harness.gateway.request("first") }
        let second = Task { try await harness.gateway.request("second") }
        await gate.untilArrived()
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        await gate.open()
        try await second.value
        #expect(!harness.gateway.calls.contains("first"))
    }

    @Test func aRequestFailsWhenTheSessionIsGone() async {
        let gateway = FakeAuthGateway()
        var session: AppSession? = AppSession(gateway: gateway)
        #expect(session?.screen == .starting)
        session = nil
        await #expect(throws: Never.self) { try await gateway.request() }
        gateway.gate.close(for: 1)
        await #expect(throws: CancellationError.self) { try await gateway.request() }
    }

    @Test func anAccountAnotherDeviceMovedToAVaultWithTheSamePassphraseStaysOpen() async throws {
        let harness = await BiometricHarness.offlineUnlock("unmigrated")
        let store = harness.store("unmigrated")
        let passphrase = harness.base.account("unmigrated").rightPassphrase
        let elsewhere = try #require(try await PassphraseUnlock.unlock(passphrase: passphrase, reader: store).unlocked)
        try await VaultMigration.migrate(try #require(elsewhere.followUp.migration), passphrase: passphrase, store: store)
        #expect(VaultMetadata.read(store.metadata["vault"]).vault != nil)
        harness.gateway.reads(.answer)
        try await harness.gateway.request()
        #expect(harness.session.screen == .unlocked)
    }
}

@MainActor
@Suite("Unlock without a connection: when there is no copy to use", .serialized)
struct OfflineUnlockNoCopyTests {
    /// A key that is not in the table is an answer too: the copy is not used and not replaced,
    /// and setup never shows.
    @Test(arguments: [FakeAuthGateway.ReadBehaviour.serverError, .keyNotInTable, .rejectSession, .cancelled])
    func anAnswerOrACancelledReadIsNeverReplacedByTheCopy(behaviour: FakeAuthGateway.ReadBehaviour) async {
        for usesFaceID in [false, true] {
            let harness = await BiometricHarness.offlineLaunch(faceID: true)
            harness.keyRecords.used = []
            let records = harness.keyRecords.stored
            harness.gateway.reads(behaviour)
            if usesFaceID {
                await harness.session.unlockWithBiometrics()
            } else {
                await harness.enter(harness.base.account("migrated").rightPassphrase)
            }
            #expect(harness.session.screen == (behaviour == .rejectSession ? .signIn : .locked))
            #expect(harness.session.keyHolder.isEmpty)
            #expect(!harness.keyRecords.used.contains("load"))
            if behaviour == .keyNotInTable {
                #expect(harness.notice == UnlockCopy.keyNotInTable)
                #expect(harness.keyRecords.stored == records)
                #expect(harness.keychain.itemCount == 1)
            }
        }
    }

    @Test func anAccountThatIsNoLongerSetUpSaysSoAndHasNoCopy() async {
        let harness = await BiometricHarness.offlineLaunch()
        harness.gateway.reads(.answer)
        harness.store("migrated").metadata = [:]
        await harness.enter(harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .setUp)
        #expect(harness.keyRecords.stored == nil)
    }

    @Test func withAConnectionThePassphraseChangedElsewhereIsTheOneThatOpens() async throws {
        let first = BiometricHarness(accounts: [recovery], keyRecords: FakeKeyRecordStorage())
        await first.base.signInAndUnlock(recovery)
        try await first.changePassphraseElsewhere()
        let harness = BiometricHarness(relaunching: first, as: recovery)
        await harness.session.start()
        let old = harness.base.account(recovery).rightPassphrase
        await harness.enter(old)
        #expect(harness.session.screen == .locked)
        // The launch has read the new records, so from here on the old one is refused offline too.
        harness.gateway.reads(.network)
        await harness.enter(old)
        #expect(harness.session.screen == .locked)
        await harness.enter(newPassphrase)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func aReadThatBeganBeforeAWriteDoesNotBringTheOldRecordsBack() async {
        let first = BiometricHarness(accounts: [recovery], keyRecords: FakeKeyRecordStorage())
        await first.base.signIn(recovery)
        first.gateway.writes = true
        let harness = BiometricHarness(relaunching: first, as: recovery)
        let session = harness.session
        // The read at launch hangs with the old records, and ends after all else.
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let launch = Task { await session.start() }
        await gate.untilArrived()
        harness.gateway.gateAfterRead = nil
        session.useRecoveryKey()
        await session.unlock(recoveryKey: recoveryKeyText)
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        await gate.open()
        await launch.value
        harness.gateway.reads(.network)
        session.lock()
        await harness.enter(harness.base.account(recovery).rightPassphrase)
        #expect(session.screen == .locked)
        await harness.enter(newPassphrase)
        #expect(session.screen == .unlocked)
    }

    @Test(arguments: ["none", "the Keychain fails", "not ours", "empty", "a later version", "no salt", "a moved account"])
    func withoutACopyAnOfflineLaunchAsksForAConnectionAndNeverShowsSetup(broken: String) async {
        let harness = await BiometricHarness.offlineLaunch()
        let passphrase = harness.base.account("migrated").rightPassphrase
        func replace(_ old: String, _ new: String) {
            let text = harness.keyRecords.text!
            #expect(text.contains(old))
            harness.keyRecords.stored = Data(text.replacingOccurrences(of: old, with: new).utf8)
        }
        switch broken {
        case "the Keychain fails": harness.keyRecords.loadFails = true
        case "not ours": harness.keyRecords.stored = Data("{".utf8)
        case "empty": harness.keyRecords.stored = Data("{}".utf8)
        case "a later version":
            let text = harness.keyRecords.text!
            #expect(text.hasSuffix("\"version\":1}"))
            harness.keyRecords.stored = Data((text.dropLast(2) + "2}").utf8)
        case "no salt": replace("encryption_salt", "other")
        case "a moved account":
            let salt = harness.store("migrated").metadata["encryption_salt"]!.stringValue!
            replace(salt.replacingOccurrences(of: "/", with: "\\/"), "moved")
        default: harness.keyRecords.stored = nil
        }
        #expect(harness.session.screen == .locked)
        await harness.enter(passphrase)
        #expect(harness.session.screen == .locked)
        #expect(harness.notice == UnlockCopy.network)
        #expect(harness.session.keyHolder.isEmpty)
        // Nothing was guessed at, so no try is used up.
        harness.gateway.reads(.answer)
        await harness.enter(passphrase)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func noCopyIsLeftAfterASignOutOrASecondAccount() async throws {
        let harness = BiometricHarness(accounts: ["migrated", "migrated-other-user"], keyRecords: FakeKeyRecordStorage())
        await harness.base.signInAndUnlock("migrated")
        #expect(harness.keyRecords.stored != nil)
        await harness.session.signOut()
        #expect(harness.keyRecords.stored == nil)
        await harness.base.signIn("migrated-other-user")
        let text = try #require(harness.keyRecords.text)
        #expect(text.contains(harness.userId("migrated-other-user").value))
        #expect(!text.contains(harness.userId("migrated").value))
    }

    @Test(arguments: [Result<SignedInUser?, AuthGatewayError>.success(nil), .failure(.sessionRejected)])
    func noCopyIsLeftWhenTheSignInIsLostOrRefused(restore: Result<SignedInUser?, AuthGatewayError>) async {
        let last = await BiometricHarness.offlineLaunch(faceID: true)
        #expect(last.keyRecords.stored != nil)
        let harness = BiometricHarness(relaunching: last, as: "migrated")
        harness.gateway.restore(restore)
        await harness.session.start()
        #expect(harness.session.screen == .signIn)
        #expect(harness.keyRecords.stored == nil)
        #expect(harness.keychain.itemCount == 0)
    }

    @Test func aReadThatEndsAfterASignOutStoresNothing() async {
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        await harness.base.signIn("migrated")
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let unlock = Task { await harness.enter(harness.base.account("migrated").rightPassphrase) }
        await gate.untilArrived()
        await harness.session.signOut()
        await gate.open()
        await unlock.value
        #expect(harness.keyRecords.stored == nil)
    }
}

@MainActor
@Suite("Unlock without a connection: a sign-in the Keychain cannot read", .serialized)
struct UnreadableSignInTests {
    private func launch() async -> BiometricHarness {
        let last = await BiometricHarness.offlineLaunch(faceID: true)
        let harness = BiometricHarness(relaunching: last, as: "migrated")
        harness.gateway.restore(.failure(.storedSignInUnreadable))
        await harness.session.start()
        #expect(harness.session.screen == .signIn)
        return harness
    }

    @Test func itIsNotASignOutAndIsReadAgainWhenTheAppIsInFront() async {
        let harness = await launch()
        #expect(harness.keyRecords.stored != nil)
        #expect(harness.keychain.itemCount == 1)
        harness.gateway.restore(.success(SignedInUser(id: harness.userId("migrated"))))
        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        await harness.until { harness.session.screen == .locked }
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
    }

    @Test func aSignInAfterItStartsWithNothingStored() async {
        let harness = await launch()
        harness.gateway.reads(.network)
        await harness.session.signIn(email: harness.base.account("migrated").email, password: VaultVectors.Account.password)
        #expect(harness.session.screen == .locked)
        #expect(harness.keyRecords.stored == nil)
        #expect(harness.keychain.itemCount == 0)
        // And it is not read again over the sign-in.
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .locked)
    }
}

@MainActor
@Suite("Unlock without a connection: what it must not do", .serialized)
struct OfflineUnlockSkipsTests {
    @Test(arguments: ["unmigrated-v1-key-check", "unmigrated", "migrated"])
    func itWritesNothingOffersNothingAndTurnsNothingOn(name: String) async throws {
        let harness = await BiometricHarness.offlineLaunch(name)
        harness.gateway.writes = true
        harness.gateway.calls = []
        let account = harness.base.account(name)
        await harness.enter(account.rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys.map(hex) == account.attempts.first { $0.result == "unlocked" }?.masterKeyHex)
        #expect(harness.gateway.calls == ["read"])
        // No marker for older apps: the server has not said that the row is there.
        let marked = harness.gateway.marked.count
        // The tickets hold keys too.
        let tickets = try #require(harness.base.unlocks.all.first).followUp
        #expect(tickets.migration?.master.isWiped ?? true)
        #expect(tickets.legacyKeyCheckUpgrade?.keys.isWiped ?? true)
        #expect(harness.session.biometricInvite == nil)

        await harness.session.setBiometricUnlock(true)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.keychain.confirmCount == 0)
        #expect(harness.session.biometricSetting?.note == BiometricCopy.offline(.faceID))

        // Nor once the server has confirmed it.
        harness.gateway.reads(.answer)
        try await harness.gateway.request()
        await harness.settled()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.biometricInvite == nil)
        #expect(!harness.gateway.calls.contains("write"))
        #expect(harness.gateway.marked.count == marked)
        #expect(harness.keychain.storeCalls.isEmpty)
    }

    @Test func theStoredFaceIDKeyIsNotSavedAgain() async throws {
        let harness = await BiometricHarness.offlineLaunch(faceID: true)
        let stores = harness.keychain.storeCalls.count
        await harness.enter(harness.base.account("migrated").rightPassphrase)
        harness.gateway.reads(.answer)
        try await harness.gateway.request()
        await harness.settled()
        #expect(harness.keychain.storeCalls.count == stores)
        #expect(harness.keychain.itemCount == 1)
    }

    @Test func turningFaceIDOnAsksAboutTheUnlockFirst() async throws {
        let harness = await BiometricHarness.offlineUnlock(recovery)
        try await harness.changePassphraseElsewhere()
        harness.gateway.reads(.answer)
        await harness.session.setBiometricUnlock(true)
        #expect(harness.session.screen == .locked)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.keychain.confirmCount == 0)
        #expect(harness.notice == UnlockCopy.changedElsewhere)
    }

    @Test func aRecoveryKeyOpensNothingFromTheCopy() async {
        let harness = await BiometricHarness.offlineLaunch(recovery)
        harness.session.useRecoveryKey()
        await harness.session.unlock(recoveryKey: recoveryKeyText)
        #expect(harness.session.screen == .locked)
        #expect(harness.notice == RecoveryCopy.unlockFailed)
        #expect(harness.session.pendingRecovery == nil)
    }

    private func inRecovery() async -> BiometricHarness {
        let harness = BiometricHarness(accounts: [recovery], keyRecords: FakeKeyRecordStorage())
        harness.gateway.writes = true
        await harness.base.signIn(recovery)
        harness.session.useRecoveryKey()
        await harness.session.unlock(recoveryKey: recoveryKeyText)
        #expect(harness.session.screen == .newPassphrase)
        #expect(harness.keyRecords.stored != nil)
        return harness
    }

    @Test func aNewPassphraseThatMayBeOnTheServerLeavesNoCopyOfTheOldOne() async {
        let harness = await inRecovery()
        harness.store(recovery).script(writes: .applyThenFail)
        // The write lands, its answer is lost, and the connection with it.
        let gateway = harness.gateway
        gateway.beforeWrite = { gateway.reads(.network) }
        await harness.session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(harness.session.screen == .newPassphrase)
        #expect(harness.keyRecords.stored == nil)
    }

    @Test func aNewPassphraseGoesOutOnlyOnceTheOldCopyIsGoneAndNotAfterALockMeanwhile() async {
        for locks in [false, true] {
            let harness = await inRecovery()
            let storage = harness.keyRecords, session = harness.session
            harness.gateway.beforeWrite = { #expect(storage.stored == nil) }
            storage.before = { name in
                // On the main actor, as every call of the copy.
                if name == "delete", locks { MainActor.assumeIsolated { if session.screen == .newPassphrase { session.lock() } } }
            }
            await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
            #expect(harness.gateway.allWrites.count == (locks ? 0 : 1))
            #expect(session.screen == (locks ? .locked : .unlocked))
        }
    }

    /// The Keychain refuses the delete before a new passphrase goes out.
    @Test func aCopyThatCannotBeDeletedIsNotUsed() async {
        let harness = await inRecovery()
        harness.keyRecords.deleteFails = true
        harness.keyRecords.saveFails = true
        await harness.session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.keyRecords.stored != nil)
        harness.gateway.reads(.network)
        let next = BiometricHarness(relaunching: harness, as: recovery)
        await next.session.start()
        await next.enter(next.base.account(recovery).rightPassphrase)
        #expect(next.session.screen == .locked)
        #expect(next.notice == UnlockCopy.network)
        // The delete is tried again at the next use.
        next.keyRecords.deleteFails = false
        await next.enter(next.base.account(recovery).rightPassphrase)
        #expect(next.session.screen == .locked)
        #expect(next.keyRecords.stored == nil)
    }
}

@MainActor
@Suite("The copy of the key records", .serialized)
struct KeyRecordCopyTests {
    @Test func itHoldsTheWrappedKeyTheSaltsAndTheKeyChecksAndNothingElse() async throws {
        for name in [recovery, "unmigrated"] {
            let harness = BiometricHarness(accounts: [name], keyRecords: FakeKeyRecordStorage())
            await harness.base.signInAndUnlock(name)
            let text = try #require(harness.keyRecords.text)
            let allowed: Set<String> = [
                "version", "userId", "records", "encryption_salt", "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version",
                "vault", "wrapVersion", "kekSalt", "wrappedKey", "wrapIv", "keyCheck", "keyCheckIv", "keyCheckVersion", "migratedAt",
            ]
            let fields = Set(text.matches(of: #/"([A-Za-z_]+)":/#).map { String($0.output.1) })
            #expect(fields.subtracting(allowed).isEmpty)
            let account = harness.base.account(name)
            let wrap = account.metadata["vault"]?.objectValue?["recoveryWrap"]?.objectValue?["wrappedKey"]?.stringValue
            let plain = text.replacingOccurrences(of: "\\/", with: "/")
            for secret in [account.rightPassphrase, recoveryKeyText, account.masterKey.bytes.base64EncodedString(), hex(account.masterKey), wrap] {
                if let secret { #expect(!plain.contains(secret)) }
            }
        }
    }

    private func copy(_ storage: FakeKeyRecordStorage, _ defaults: BiometricTestDefaults, user: LowercaseUUID) -> KeyRecordCopy {
        let copy = KeyRecordCopy(storage: storage, defaults: defaults.defaults)
        copy.user = { user }
        return copy
    }

    /// The marker is no key record, whoever hands it over. It is not a salt.
    @Test func theMarkerIsNeverStoredAndTheOldCopyGoes() async throws {
        let storage = FakeKeyRecordStorage(), defaults = BiometricTestDefaults()
        let store = Fixtures.web.vault.account("migrated").store
        let copy = copy(storage, defaults, user: store.userId)
        _ = try await copy.keeping(store).readAccount()
        #expect(storage.stored != nil)
        // With a vault this build can read beside it, and without.
        store.metadata["encryption_salt"] = .string("moved")
        _ = try await copy.keeping(store).readAccount()
        #expect(storage.stored == nil)
        store.metadata["vault"] = .object(["version": .integer(2)])
        _ = try await copy.keeping(store).readAccount()
        #expect(storage.stored == nil)
        #expect(!storage.used.dropFirst().contains("save"))
    }

    @Test func aReadThatBeganBeforeTheWriteWasAnsweredIsNotKept() async throws {
        let storage = FakeKeyRecordStorage(), defaults = BiometricTestDefaults()
        let store = Fixtures.web.vault.account("migrated").store
        let copy = copy(storage, defaults, user: store.userId)
        let reader = copy.keeping(store)
        _ = try await reader.readAccount()

        let gate = Gate()
        let writing = try #require(copy.keeping(mayWrite: { true }) { mayWrite in HeldWriteStore(base: store, mayWrite: mayWrite, gate: gate) })
        let write = Task { try await writing.writeMetadata(["encryption_version": .integer(1)]) }
        await gate.untilArrived()
        #expect(storage.stored == nil)
        // Begins and ends while the write is out: it may hold what was there before.
        _ = try await reader.readAccount()
        #expect(storage.stored == nil)
        // Begins while the write is out and ends after it.
        let hold = Gate()
        let late = copy.keeping(HeldReader(base: store, gate: hold))
        let read = Task { _ = try await late.readAccount() }
        await hold.untilArrived()
        await gate.open()
        try await write.value
        await hold.open()
        try await read.value
        #expect(storage.stored == nil)
        // The read-back.
        _ = try await writing.readAccount()
        #expect(storage.stored != nil)
    }

    private struct HeldWriteStore: AccountMetadataStore {
        let base: FakeAccountStore
        let mayWrite: @Sendable () async -> Bool
        let gate: Gate
        func readAccount() async throws -> AccountMetadata { try await base.readAccount() }
        func writeMetadata(_ patch: [String: JSONValue]) async throws {
            guard await mayWrite() else { return }
            await gate.pass()
            try await base.writeMetadata(patch)
        }
    }

    private struct HeldReader: AccountMetadataReader {
        let base: FakeAccountStore
        let gate: Gate
        func readAccount() async throws -> AccountMetadata {
            let account = try await base.readAccount()
            await gate.pass()
            return account
        }
    }

    @Test func aCopyThatCannotBeStoredTakesTheOldOneWithIt() async throws {
        let storage = FakeKeyRecordStorage(), defaults = BiometricTestDefaults()
        let store = Fixtures.web.vault.account("migrated").store
        let copy = copy(storage, defaults, user: store.userId)
        _ = try await copy.keeping(store).readAccount()
        storage.saveFails = true
        setVaultField(store, "keyCheckVersion", .integer(2))
        _ = try await copy.keeping(store).readAccount()
        #expect(storage.stored == nil)
        #expect(copy.load(for: store.userId) == nil)
    }

    @Test func anotherUsersCopyIsRefused() async throws {
        let storage = FakeKeyRecordStorage(), defaults = BiometricTestDefaults()
        let store = Fixtures.web.vault.account("migrated").store
        let copy = copy(storage, defaults, user: store.userId)
        _ = try await copy.keeping(store).readAccount()
        #expect(copy.load(for: store.userId) != nil)
        #expect(copy.load(for: LowercaseUUID("0a0b0c0d-1111-4222-8333-44445555ffff")!) == nil)
        // An answer about someone who is not signed in here is not kept either.
        storage.stored = nil
        copy.user = { nil }
        _ = try await copy.keeping(store).readAccount()
        #expect(storage.stored == nil)
    }

    @Test func theFirstLaunchAfterAnInstallDeletesIt() async {
        let storage = FakeKeyRecordStorage()
        storage.stored = Data("fake".utf8)
        storage.deleteFails = true
        let first = BiometricHarness(accounts: ["migrated"], installed: false, keyRecords: storage)
        // It could not be deleted, so the next launch is a first launch again.
        #expect(!first.testDefaults.defaults.bool(forKey: BiometricUnlock.installMarkerKey))
        storage.deleteFails = false
        let second = BiometricHarness(relaunching: first, as: "migrated")
        #expect(storage.stored == nil)
        #expect(second.testDefaults.defaults.bool(forKey: BiometricUnlock.installMarkerKey))
        // And the one after that keeps what is there.
        storage.stored = Data("fake".utf8)
        _ = BiometricHarness(relaunching: second, as: "migrated")
        #expect(storage.stored != nil)
    }
}

@MainActor
@Suite("Unlock without a connection: where it opens the notes", .serialized)
struct OfflineUnlockOpensTests {
    @Test func aWrongPassphraseCountsTowardsTheLockoutAndSaysWhatAChangeElsewhereNeeds() async {
        let harness = await BiometricHarness.offlineLaunch()
        for left in stride(from: UnlockCopy.maxFailedAttempts - 1, to: 0, by: -1) {
            await harness.enter("not the passphrase 1")
            #expect(harness.notice == UnlockCopy.wrongPassphrase(attemptsRemaining: left, isOffline: true))
        }
        await harness.enter("not the passphrase 1")
        #expect(harness.session.unlockNotice == .lockedOut)
        await harness.enter(harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .locked)
    }

    @Test func aSignInIsEnoughForACopy() async {
        let first = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        await first.base.signIn("migrated")
        first.gateway.reads(.network)
        let harness = BiometricHarness(relaunching: first, as: "migrated")
        await harness.session.start()
        await harness.enter(harness.base.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func faceIDOpensTheNotesOfflineAndIsAskedAboutTheSameWay() async throws {
        let harness = await BiometricHarness.offlineLaunch(recovery, faceID: true)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys.map(hex) == hex(harness.base.account(recovery).masterKey))
        try await harness.changePassphraseElsewhere()
        harness.gateway.reads(.answer)
        try? await harness.gateway.request()
        #expect(harness.session.screen == .locked)
        #expect(harness.keychain.itemCount == 0)
    }

    @Test func faceIDWithoutACopyOpensNothingAndKeepsItsKey() async throws {
        let harness = await BiometricHarness.offlineLaunch(faceID: true)
        harness.keyRecords.stored = nil
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .locked)
        #expect(harness.notice == UnlockCopy.network)
        #expect(harness.keychain.itemCount == 1)
        #expect(try #require(harness.keychain.returnedKeys.last).isWiped)
    }

    /// The key behind Face ID is of another generation than the copy.
    @Test func faceIDMustMatchTheGenerationOfTheCopy() async throws {
        let harness = await BiometricHarness.offlineLaunch(faceID: true)
        let item = try #require(harness.keychain.item(for: harness.userId("migrated")))
        var info = item.info
        info.keyCheckVersion = 2
        harness.keychain.plant(key: item.key, info: info, for: info.userId)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .locked)
        #expect(harness.notice == BiometricCopy.needsPassphrase(.faceID))
    }

    @Test func itIsAskedAboutWhenTheAppIsBackInFrontWithNothingToSend() async throws {
        let harness = await BiometricHarness.offlineUnlock(recovery)
        try await harness.changePassphraseElsewhere()
        // Still offline: nothing changes, and nothing is said.
        let reads = harness.gateway.readCount
        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        await harness.until { harness.gateway.readCount > reads }
        #expect(harness.session.screen == .unlocked)
        #expect(harness.notice == nil)
        harness.gateway.reads(.answer)
        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        await harness.until { harness.session.screen == .locked }
        #expect(harness.notice == UnlockCopy.changedElsewhere)
    }

    /// The phone itself may be locked then: iOS is not asked what Face ID can do.
    @Test func aChangeFoundInTheBackgroundLocksThereAndAsksAboutFaceIDOnlyOnTheReturn() async throws {
        let harness = await BiometricHarness.offlineLaunch(recovery, faceID: true)
        await harness.session.unlockWithBiometrics()
        try await harness.changePassphraseElsewhere()
        harness.gateway.reads(.answer)
        harness.session.didEnterBackground()
        let asked = harness.keychain.availabilityCount
        try? await harness.gateway.request()
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.availabilityCount == asked)
        harness.session.didBecomeActive()
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.notice == UnlockCopy.changedElsewhere)
    }

    @Test func anAutoLockAndALockKeepTheCopy() async {
        let harness = await BiometricHarness.offlineUnlock()
        for reason in [AppSession.LockReason.manual, .autoLock] {
            harness.session.lock(reason: reason)
            await harness.enter(harness.base.account("migrated").rightPassphrase)
            #expect(harness.session.screen == .unlocked)
        }
    }

    /// An unlock that waits for the server is locked by the auto-lock too, and the copy then
    /// opens nothing.
    @Test func anUnlockOverTakenByAnAutoLockOpensNothing() async throws {
        let harness = await BiometricHarness.offlineLaunch()
        let gate = Gate()
        harness.gateway.gateBeforeRead = gate
        let session = harness.session
        let unlock = Task { await harness.enter(harness.base.account("migrated").rightPassphrase) }
        await gate.untilArrived()
        session.lock(reason: .autoLock)
        await gate.open()
        await unlock.value
        #expect(session.screen == .locked)
        #expect(session.keyHolder.isEmpty)
        #expect(session.unconfirmed == nil)
        #expect(try #require(harness.base.unlocks.all.last).keys.isWiped)
        await #expect(throws: Never.self) { try await harness.gateway.request() }
    }

    @Test func anUnlockWithAConnectionIsNotAskedAbout() async throws {
        let harness = BiometricHarness(accounts: ["migrated"], keyRecords: FakeKeyRecordStorage())
        await harness.base.signInAndUnlock("migrated")
        await harness.settled()
        harness.gateway.calls = []
        harness.session.didEnterBackground()
        harness.session.didBecomeActive()
        try await harness.gateway.request()
        #expect(harness.gateway.calls == ["request"])
    }
}
