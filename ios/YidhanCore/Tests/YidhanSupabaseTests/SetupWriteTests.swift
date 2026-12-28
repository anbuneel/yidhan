import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-5: new account setup on the phone, through the real AppSession, the real Supabase
// setup store and the recording client. The account starts with no `encryption_salt`
// and no vault, and one field no build knows. Every passphrase, key and id is fake.
//
// Serialized: each test runs Argon2id at least once, and in parallel they starve the CI
// runner (see the Face ID suites).

private let newUserId = "0b1e5e75-0000-4000-8000-000000001695"
private let newEmail = "new-reader@example.invalid"
private let passphrase = "Fake setup passphrase 169"

private func newAccount(provider: String = "email") -> FakeSupabaseServer.Account {
    FakeSupabaseServer.Account(
        email: newEmail,
        password: VectorAccounts.password,
        userId: newUserId,
        metadata: ["some_future_field": .object(["kept": .bool(true)]), "full_name": .string("Fake Reader")],
        provider: provider
    )
}

private let minVersionCheck = "GET /rest/v1/schema_version?select=min_ios_version"

private let signInAndCheck = [
    "POST /auth/v1/token?grant_type=password",
    // The setup check: no row, and the auth server knows of no key. So the setup screen.
    "GET vault", "GET /auth/v1/user",
    // Separate fail-open min_ios_version check before setup starts.
    minVersionCheck,
]

/// The setup's one write: the procedure's read, the insert, the read-back.
private let setupWrite = ["GET vault", "GET /auth/v1/user", "POST vault", "GET vault"]

/// Asking about the marker for older apps, and leaving it.
private let marker = ["GET /auth/v1/user", "PUT /auth/v1/user"]

private let setupFieldsWritten = [
    "encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version",
    "encryption_salt", "encryption_version", "vault",
]

@MainActor
enum SetupSession {
    static func recorder() -> Recorder {
        Recorder(policy: MetadataWritePolicy(allowsSetup: true))
    }

    /// Signed in on the setup screen.
    static func onSetUp(_ recorder: Recorder, account: FakeSupabaseServer.Account = newAccount(), now: (@MainActor () -> ContinuousClock.Instant)? = nil) async -> AppSession {
        recorder.server.add(account)
        let session = now.map { AppSession(gateway: recorder.gateway(), now: $0) } ?? AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: account.password)
        #expect(session.screen == .setUp)
        return session
    }

    /// Through step 1 and the "I've saved it" tap. Returns the key shown.
    static func toConfirm(_ session: AppSession) async throws -> String {
        await session.prepareSetup(passphrase: passphrase, confirmation: passphrase)
        #expect(session.setupStep == .recoveryKey)
        let key = try #require(session.setupRecoveryKey)
        session.recoveryKeySaved()
        #expect(session.setupStep == .confirmRecoveryKey)
        return key
    }
}

@MainActor
@Suite("Account setup on the phone", .serialized)
struct SetupWriteTests {
    @Test func setupWritesOnceThenTheVaultOpensWithThePassphraseAndTheRecoveryKey() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        // Nothing written before the key is typed back.
        #expect(recorder.writes.isEmpty)
        #expect(session.keyHolder.isEmpty)

        // The key typed back the way a reader might: lowercase, spaces for hyphens.
        await session.saveSetup(typedRecoveryKey: key.lowercased().replacingOccurrences(of: "-", with: " "))
        #expect(session.setupStep == .done)
        #expect(session.setupError == nil)
        #expect(session.setupRecoveryKey == nil)
        // Confirmed, but the library is not open yet.
        #expect(session.keyHolder.isEmpty)
        #expect(session.screen == .setUp)

        session.openSetUpNotes()
        #expect(session.screen == .unlocked)
        let held = try #require(session.keyHolder.keys)
        await session.followUpsFinished()

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.requests.map(\.description).filter { $0 != minVersionCheck } == signInAndCheck.filter { $0 != minVersionCheck } + setupWrite + marker)
        #expect(recorder.writtenData.map { $0.keys.sorted() } == [setupFieldsWritten])

        let after = recorder.account(newUserId)
        #expect(unlockPath(passphrase, after) == .vault)
        #expect(await recoveryKeyOpens(key, after))
        // The held key is the vault's K.
        guard case .unlocked(let unlocked)? = try? PassphraseUnlock.unlock(passphrase: passphrase, account: after) else {
            Issue.record("the passphrase did not open the new vault")
            return
        }
        #expect(hex(unlocked.keys) == hex(held))
        #expect(unlocked.followUp.migration == nil && unlocked.followUp.legacyKeyCheckUpgrade == nil)
        unlocked.followUp.wipe()
        #expect(after.metadata["encryption_version"] == .integer(1))
        // An older app now finds a key, and offers no setup. The rest of `user_metadata` stays.
        #expect(sameBytes(recorder.server.userMetadata(userId: newUserId), newAccount().metadata.merging(MovedMarker.fields) { $1 }))
    }

    // MARK: Should not fire

    /// The other device's setup is there at the procedure's read, or lands between that read
    /// and the write.
    @Test(arguments: [false, true])
    func setupStopsWhenAnotherDeviceFinishedFirstAndWritesNothing(isLate: Bool) async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        let otherDevice = VectorAccounts.named("migrated").metadata
        if isLate {
            recorder.server.changeRecordsBeforeNextWrite(userId: newUserId) { $0 = otherDevice }
        } else {
            recorder.server.changeRecords(userId: newUserId) { $0 = otherDevice }
        }

        await session.saveSetup(typedRecoveryKey: key)

        await session.followUpsFinished()
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        // A late one refuses the insert, and the row is read again. No marker: this device's
        // setup is not stored.
        #expect(recorder.requests.map(\.description).filter { $0 != minVersionCheck } == signInAndCheck.filter { $0 != minVersionCheck } + (isLate ? setupWrite : ["GET vault"]))
        #expect(sameBytes(recorder.server.records(userId: newUserId), otherDevice))
        // Sent to unlock with the other device's passphrase. Nothing held.
        #expect(session.screen == .locked)
        #expect(session.unlockNoticeText == SetupCopy.setUpElsewhere)
        #expect(session.keyHolder.isEmpty)
        #expect(session.setupKeys == nil)
        #expect(session.accountSetup == nil)
        #expect(session.setupRecoveryKey == nil)
    }

    @Test func anAccountThatAlreadyHasAVaultNeverReachesSetup() async throws {
        let recorder = SetupSession.recorder()
        let account = VectorAccounts.named("migrated")
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        #expect(session.screen == .locked)
        await session.prepareSetup(passphrase: passphrase, confirmation: passphrase)
        await session.saveSetup(typedRecoveryKey: "anything")
        #expect(session.accountSetup == nil)
        #expect(recorder.writes.isEmpty)
        #expect(recorder.requests.map(\.description) == ["POST /auth/v1/token?grant_type=password", "GET vault"])
    }

    /// An app from before the table made a key while this one was saving. The database refuses
    /// the insert, and the reader is told as for any other device.
    @Test func setupStopsWhenAnOldAppMadeAKeyMeanwhile() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        let theirs = VectorAccounts.named("migrated").metadata
        let held = HeldReply()
        recorder.server.holdNextWrite(held)
        let save = Task { await session.saveSetup(typedRecoveryKey: key) }
        await held.untilArrived()
        recorder.server.setUserMetadata(theirs, userId: newUserId)
        held.open()
        await save.value
        await session.followUpsFinished()
        #expect(session.screen == .locked)
        #expect(session.unlockNoticeText == SetupCopy.setUpElsewhere)
        #expect(session.keyHolder.isEmpty && session.setupKeys == nil)
        #expect(recorder.server.records(userId: newUserId) == nil)
        #expect(sameBytes(recorder.server.userMetadata(userId: newUserId), theirs))
        // Its key is in no row, so nothing opens here, and setup never shows.
        await session.unlock(passphrase: VectorAccounts.named("migrated").rightPassphrase)
        #expect(session.screen == .locked)
        #expect(session.unlockNoticeText == UnlockCopy.keyNotInTable)
        #expect(recorder.markers == 0)
    }

    /// The marker goes only once the row is known to be stored: the database refuses a setup
    /// after it. One that was lost follows at the next passphrase unlock.
    @Test func noMarkerBeforeTheRowIsStoredAndALostOneFollowsAtTheNextUnlock() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        recorder.server.scriptWrites(.refuse(.json(status: 500, [:])))
        await session.saveSetup(typedRecoveryKey: key)
        await session.followUpsFinished()
        #expect(session.setupError == SetupCopy.notSavedYet)
        #expect(recorder.markers == 0)

        recorder.server.scriptMarkers(.failure(URLError(.networkConnectionLost)))
        await session.saveSetup(typedRecoveryKey: key)
        await session.followUpsFinished()
        #expect(session.setupStep == .done)
        #expect(recorder.markers == 1)
        #expect(sameBytes(recorder.server.userMetadata(userId: newUserId), newAccount().metadata))
        session.openSetUpNotes()
        session.lock()
        await session.unlock(passphrase: passphrase)
        await session.followUpsFinished()
        #expect(recorder.server.userMetadata(userId: newUserId)?["encryption_salt"] == .string("moved"))
    }

    @Test func aLostReplyThenARetryWritesOnceAndTheSavedKeyStillOpens() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))

        await session.saveSetup(typedRecoveryKey: key)
        // The write landed; its answer did not. Not "done", no key held, Back closed.
        #expect(session.setupStep == .confirmRecoveryKey)
        #expect(session.setupError == SetupCopy.notSavedYet)
        #expect(session.setupWriteSent)
        #expect(session.keyHolder.isEmpty)
        #expect(session.setupKeys == nil)
        session.backToPassphrase()
        #expect(session.setupStep == .confirmRecoveryKey)
        #expect(session.setupRecoveryKey == key)

        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.setupStep == .done)
        session.openSetUpNotes()
        #expect(session.screen == .unlocked)
        await session.followUpsFinished()

        // One write. The retry read the account, saw its own setup and only read back.
        #expect(recorder.writes.count == 1)
        #expect(recorder.requests.map(\.description).filter { $0 != minVersionCheck } == signInAndCheck.filter { $0 != minVersionCheck } + setupWrite.prefix(3) + ["GET vault", "GET vault"] + marker)
        let after = recorder.account(newUserId)
        #expect(await recoveryKeyOpens(key, after))
        #expect(unlockPath(passphrase, after) == .vault)
    }

    @Test func aFailedReadBackSaysNotSavedYetAndHoldsNoKey() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        recorder.server.failAccountRead(afterSkipping: 1, with: URLError(.timedOut))

        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.setupStep == .confirmRecoveryKey)
        #expect(session.setupError == SetupCopy.notSavedYet)
        #expect(session.keyHolder.isEmpty)
        #expect(session.setupKeys == nil)
        #expect(session.screen == .setUp)
    }

    @Test func noKeyIsHeldWhileTheReadBackIsOnTheWire() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        // The procedure's read-back, the second read of the row.
        let held = HeldReply()
        recorder.server.holdAccountRead(afterSkipping: 1, held)
        let save = Task { await session.saveSetup(typedRecoveryKey: key) }
        await held.untilArrived()
        #expect(recorder.writes.count == 1)
        #expect(session.keyHolder.isEmpty)
        #expect(session.setupKeys == nil)
        #expect(session.setupStep == .confirmRecoveryKey)
        held.open()
        await save.value
        #expect(session.setupStep == .done)
        #expect(session.setupKeys != nil)
    }

    @Test(arguments: [
        ("Short1!", "Short1!", PassphrasePolicy.Violation.tooShort.message),
        ("onlylowercaseletters", "onlylowercaseletters", PassphrasePolicy.Violation.tooFewCharacterClasses.message),
        (passphrase, passphrase + " ", SetupCopy.mismatch),
    ])
    func aWeakShortOrMismatchedPassphraseWritesNothing(typed: String, confirmation: String, message: String) async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        await session.prepareSetup(passphrase: typed, confirmation: confirmation)
        #expect(session.setupError == message)
        #expect(session.setupStep == .passphrase)
        #expect(session.accountSetup == nil)
        #expect(session.setupRecoveryKey == nil)
        #expect(recorder.requests.map(\.description).filter { $0 != minVersionCheck } == signInAndCheck.filter { $0 != minVersionCheck })
        #expect(!message.contains(typed))
    }

    @Test func aMistypedRecoveryKeyWritesNothing() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let key = try await SetupSession.toConfirm(session)
        // One character off is a different key.
        var wrong = Array(key)
        wrong[0] = wrong[0] == "A" ? "B" : "A"
        await session.saveSetup(typedRecoveryKey: String(wrong))
        #expect(session.setupError == SetupCopy.keyNotMatchingYet)
        #expect(session.setupStep == .confirmRecoveryKey)
        #expect(recorder.requests.map(\.description).filter { $0 != minVersionCheck } == signInAndCheck.filter { $0 != minVersionCheck })
    }

    enum Exit: String, CaseIterable { case signOut, switchAccount, autoLock }

    /// 0: the procedure's read, just before the write; nothing is written. 1: its
    /// read-back, after the write landed; the vault is on the server, and
    /// the next sign-in unlocks it, but this session keeps no key and shows nothing.
    @Test(arguments: Exit.allCases, [0, 1])
    func aSignOutSwitchOrLockMidSaveHoldsNoKeyAndShowsNothing(exit: Exit, heldRead: Int) async throws {
        let recorder = SetupSession.recorder()
        let clock = WriteTestClock()
        let session = await SetupSession.onSetUp(recorder, now: clock.now)
        let other = VectorAccounts.named("migrated")
        recorder.server.add(other)
        let key = try await SetupSession.toConfirm(session)

        let held = HeldReply()
        recorder.server.holdAccountRead(afterSkipping: heldRead, held)
        let save = Task { await session.saveSetup(typedRecoveryKey: key) }
        await held.untilArrived()
        switch exit {
        case .signOut:
            await session.signOut()
        case .switchAccount:
            await session.signOut()
            await session.signIn(email: other.email, password: VectorAccounts.password)
            #expect(session.screen == .locked)
        case .autoLock:
            session.didEnterBackground()
            clock.advance(by: AppSession.defaultAutoLockAfter)
            session.didBecomeActive()
            #expect(session.screen == .setUp)
            #expect(session.setupStep == .passphrase)
        }
        let screenAfterExit = session.screen
        held.open()
        await save.value

        await session.followUpsFinished()
        #expect(recorder.writes.count == heldRead)
        // The row is known to be stored only when the read-back came. Signed out or as someone
        // else, no marker goes: the next unlock leaves it.
        #expect(recorder.markers == (heldRead == 1 && exit == .autoLock ? 1 : 0))
        #expect(session.screen == screenAfterExit)
        #expect(session.keyHolder.isEmpty)
        #expect(session.setupKeys == nil)
        #expect(session.setupError == nil)
        #expect(session.setupStep == .passphrase)
        #expect(session.accountSetup == nil)
        #expect(session.setupRecoveryKey == nil)
        #expect((recorder.server.records(userId: newUserId) == nil) == (heldRead == 0))
        // Nothing is left busy: the screen after the exit works.
        #expect(!session.isWorking)
        if exit == .autoLock, heldRead == 0 {
            await session.prepareSetup(passphrase: passphrase, confirmation: passphrase)
            #expect(session.setupStep == .recoveryKey)
            #expect(session.setupRecoveryKey != nil)
        }
    }

    /// An auto-lock while the passphrase step's Argon2id runs: back to step 1, not busy.
    @Test func anAutoLockWhilePreparingLeavesStepOneUsable() async throws {
        let recorder = SetupSession.recorder()
        let clock = WriteTestClock()
        let session = await SetupSession.onSetUp(recorder, now: clock.now)
        let prepare = Task { await session.prepareSetup(passphrase: passphrase, confirmation: passphrase) }
        while !session.isWorking { await Task.yield() }
        session.didEnterBackground()
        clock.advance(by: AppSession.defaultAutoLockAfter)
        session.didBecomeActive()
        #expect(!session.isWorking)
        await prepare.value
        #expect(!session.isWorking)
        #expect(session.setupStep == .passphrase)
        #expect(session.setupRecoveryKey == nil)
        #expect(session.accountSetup == nil)
        #expect(recorder.requests.map(\.description).filter { $0 != minVersionCheck } == signInAndCheck.filter { $0 != minVersionCheck })
    }

    @Test func aLockOnStepThreeGoesToUnlockAndKeepsNothing() async throws {
        let recorder = SetupSession.recorder()
        let clock = WriteTestClock()
        let session = await SetupSession.onSetUp(recorder, now: clock.now)
        let key = try await SetupSession.toConfirm(session)
        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.setupStep == .done)
        let keys = try #require(session.setupKeys)

        session.didEnterBackground()
        clock.advance(by: AppSession.defaultAutoLockAfter)
        session.didBecomeActive()
        #expect(session.screen == .locked)
        #expect(session.setupKeys == nil)
        #expect(keys.isWiped)
        #expect(session.keyHolder.isEmpty)
        // The new passphrase unlocks it.
        await session.unlock(passphrase: passphrase)
        #expect(session.screen == .unlocked)
    }

    @Test func backFromStepTwoPutsTheKeyAwayAndContinueMakesANewOne() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        await session.prepareSetup(passphrase: passphrase, confirmation: passphrase)
        let first = try #require(session.setupRecoveryKey)
        session.backToPassphrase()
        #expect(session.setupStep == .passphrase)
        #expect(session.setupRecoveryKey == nil)
        #expect(session.accountSetup == nil)
        await session.prepareSetup(passphrase: passphrase, confirmation: passphrase)
        #expect(try #require(session.setupRecoveryKey) != first)
        #expect(recorder.writes.isEmpty)
    }

    @Test func thePassphraseAndRecoveryKeyAreNeverStoredSentOrShownInAnError() async throws {
        let recorder = SetupSession.recorder()
        let keychain = MemoryKeychain()
        let defaults = SuiteDefaults()
        // Face ID on for this account, as if turned on before: setup must still store
        // nothing in the Keychain.
        defaults.defaults.set(Data([7]), forKey: BiometricUnlock.settingKey(for: LowercaseUUID(newUserId)!))
        recorder.server.add(newAccount())
        let session = AppSession(gateway: recorder.gateway())
        session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))
        await session.start()
        await session.signIn(email: newEmail, password: VectorAccounts.password)
        let key = try await SetupSession.toConfirm(session)
        // A failure on the way, so an error line is shown.
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        await session.saveSetup(typedRecoveryKey: key)
        let error = try #require(session.setupError)
        await session.saveSetup(typedRecoveryKey: key)
        session.openSetUpNotes()
        #expect(session.screen == .unlocked)

        let canonicalKey = key.replacingOccurrences(of: "-", with: "")
        for secret in [passphrase, key, canonicalKey] {
            #expect(!error.contains(secret))
            #expect(!recorder.allSentText.contains(secret))
            #expect(!recorder.requests.contains { $0.headers.values.contains { $0.contains(secret) } })
        }
        // Nothing stored in the Keychain by setup, and nothing in defaults but the setting.
        #expect(keychain.storedKeys.isEmpty)
        let stored = defaults.defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("yidhan") }
        #expect(Set(stored.keys) == [BiometricUnlock.settingKey(for: LowercaseUUID(newUserId)!), BiometricUnlock.installMarkerKey])
        // The session keeps neither once setup is over.
        #expect(session.setupRecoveryKey == nil)
        #expect(session.accountSetup == nil)
    }
}

@Suite("Setup store rules")
struct SetupStoreRuleTests {
    @Test func onlyTheSetupStoreMayWriteTheSaltAndTheVersion() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy(allowsSetup: true))
        recorder.server.add(newAccount())
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: newEmail, password: VectorAccounts.password)
        let userId = LowercaseUUID(newUserId)!
        let patch: [String: JSONValue] = ["encryption_salt": .string("AAAAAAAAAAAAAAAAAAAAAA=="), "encryption_version": .integer(1)]

        let vaultStore = gateway.metadataStore(for: userId, mayWrite: { true })!
        _ = try await vaultStore.readAccount()
        await #expect(throws: MetadataStoreRefusal.fieldNotWritable) { try await vaultStore.writeMetadata(patch) }
        #expect(recorder.writes.isEmpty)
    }

    @Test func theSetupStoreRefusesAnAccountThatHasASaltOrAVault() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy(allowsSetup: true))
        let account = VectorAccounts.named("unmigrated")
        recorder.server.add(account)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: VectorAccounts.password)
        let store = gateway.accountSetupStore(for: LowercaseUUID(account.userId)!, mayWrite: { true })!
        _ = try await store.readAccount()
        // Even a patch that leaves the salt as it is: an account with a salt is set up.
        await #expect(throws: VaultProcedureError.alreadySetUp) {
            try await store.writeMetadata(["encryption_version": .integer(1)])
        }
        #expect(recorder.writes.isEmpty)
    }

    @Test func theSetupStoreAsksMayWriteLast() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy(allowsSetup: true))
        recorder.server.add(newAccount())
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: newEmail, password: VectorAccounts.password)
        let store = gateway.accountSetupStore(for: LowercaseUUID(newUserId)!, mayWrite: { false })!
        _ = try await store.readAccount()
        await #expect(throws: VaultProcedureError.discarded) {
            try await store.writeMetadata(["encryption_version": .integer(1)])
        }
        #expect(recorder.writes.isEmpty)
    }
}
