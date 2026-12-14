import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The suggested passphrase and the starter notes in setup on the phone, through the real
// AppSession and the recording client. The sync owner is a recorder; the real one is in
// StarterNoteSeedingTests (YidhanStoreTests). Every passphrase, key and id is fake.
//
// Serialized: each test runs Argon2id, and in parallel they starve the CI runner.

private let newUserId = "0b1e5e75-0000-4000-8000-0000000005e7"
private let newEmail = "new-reader-extras@example.invalid"

private func newAccount() -> FakeSupabaseServer.Account {
    FakeSupabaseServer.Account(email: newEmail, password: VectorAccounts.password, userId: newUserId, metadata: [:])
}

/// Records the starter-note calls. Opens a sync for `testUser` only, as the real owner
/// opens one for the configured test account only.
@MainActor
private final class SeedRecorder: SessionSync {
    var testUser: LowercaseUUID?
    private(set) var open: LowercaseUUID?
    private(set) var seeds: [(userId: LowercaseUUID, keyHex: String)] = []
    var onLocalChange: (@MainActor () -> Void)?
    var onSessionRefused: (@MainActor () -> Void)?

    init(testUser: LowercaseUUID? = LowercaseUUID(newUserId)) { self.testUser = testUser }

    func vaultOpened(userId: LowercaseUUID, keyHolder: VaultKeyHolder) -> Bool {
        guard userId == testUser else { return false }
        open = userId
        return true
    }
    func vaultClosing() { open = nil }
    func clearLocalData() {}
    func appBecameActive() {}
    func appEnteredBackground() {}
    func isOpen(for userId: LowercaseUUID) -> Bool { open == userId }
    func localLibrary(keys: MasterKey, userId: LowercaseUUID, refresh: Bool) async -> Result<[LibraryNote], LibraryFailure> { .success([]) }
    func seedStarterNotes(userId: LowercaseUUID, keys: MasterKey) -> Bool {
        seeds.append((userId, hex(keys)))
        return true
    }
    func writesNotes(for userId: LowercaseUUID) -> Bool { userId == testUser }
}

@MainActor
private enum Extras {
    /// Signed in on setup step 1, with `sync` attached.
    static func onSetUp(_ recorder: Recorder, sync: SeedRecorder? = SeedRecorder(), now: (@MainActor () -> ContinuousClock.Instant)? = nil) async -> AppSession {
        recorder.server.add(newAccount())
        let session = now.map { AppSession(gateway: recorder.gateway(), now: $0) } ?? AppSession(gateway: recorder.gateway())
        if let sync { session.attachSync(sync) }
        await session.start()
        await session.signIn(email: newEmail, password: VectorAccounts.password)
        #expect(session.screen == .setUp)
        return session
    }

    /// Step 1 with the suggestion, through to step 2 typed back. Returns the suggestion
    /// used and the recovery key.
    static func toConfirmWithSuggestion(_ session: AppSession) async throws -> (passphrase: String, key: String) {
        session.showSetupSuggestion()
        let suggestion = try #require(session.setupSuggestion)
        await session.prepareSetupWithSuggestion()
        #expect(session.setupStep == .recoveryKey)
        let key = try #require(session.setupRecoveryKey)
        session.recoveryKeySaved()
        return (suggestion, key)
    }

    /// The whole setup with the suggestion, to the open library.
    static func setUpWithSuggestion(_ session: AppSession) async throws -> String {
        let (passphrase, key) = try await toConfirmWithSuggestion(session)
        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.setupStep == .done)
        session.openSetUpNotes()
        #expect(session.screen == .unlocked)
        return passphrase
    }
}

@MainActor
@Suite("Suggested passphrase: where it should not show or stay", .serialized)
struct SetupSuggestionShouldNotFireTests {
    @Test func theUnlockSignInAndRecoveryScreensDrawNone() async throws {
        // Signed out.
        let signedOut = AppSession(gateway: Recorder().gateway())
        await signedOut.start()
        #expect(signedOut.screen == .signIn)
        signedOut.showSetupSuggestion()
        signedOut.anotherSetupSuggestion()
        #expect(signedOut.setupSuggestion == nil)

        // The unlock screen of an account that has a vault, passphrase and recovery-key forms.
        let recorder = Recorder(policy: MetadataWritePolicy())
        let locked = await WriteSession.signedIn(VectorAccounts.named("migrated"), recorder: recorder)
        locked.showSetupSuggestion()
        locked.useRecoveryKey()
        locked.showSetupSuggestion()
        locked.anotherSetupSuggestion()
        #expect(locked.setupSuggestion == nil)

        // The new-passphrase screen after a recovery-key unlock: the web offers none there.
        let recovery = await WriteSession.inRecovery(recorder: Recorder(policy: MetadataWritePolicy()))
        recovery.showSetupSuggestion()
        recovery.anotherSetupSuggestion()
        #expect(recovery.setupSuggestion == nil)
    }

    @Test func stepsTwoAndThreeDrawNone() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        let (_, key) = try await Extras.toConfirmWithSuggestion(session)
        session.showSetupSuggestion()
        #expect(session.setupSuggestion == nil, "step 2")
        await session.saveSetup(typedRecoveryKey: key)
        session.showSetupSuggestion()
        #expect(session.setupSuggestion == nil, "step 3")
    }

    @Test func continueTakesItOutAndBackDrawsANewOne() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        session.showSetupSuggestion()
        let first = try #require(session.setupSuggestion)
        await session.prepareSetupWithSuggestion()
        #expect(session.setupSuggestion == nil)
        session.backToPassphrase()
        #expect(session.setupSuggestion == nil)
        session.showSetupSuggestion()
        #expect(try #require(session.setupSuggestion) != first)
    }

    @Test func anAutoLockOnStepOneClearsIt() async throws {
        let recorder = SetupSession.recorder()
        let clock = WriteTestClock()
        let session = await Extras.onSetUp(recorder, now: clock.now)
        session.showSetupSuggestion()
        #expect(session.setupSuggestion != nil)
        session.didEnterBackground()
        clock.advance(by: AppSession.defaultAutoLockAfter)
        session.didBecomeActive()
        #expect(session.setupSuggestion == nil)
    }

    /// A short trip away keeps it, as the web keeps it in a background tab. The privacy
    /// cover hides it in the App Switcher.
    @Test func aShortTripAwayKeepsIt() async throws {
        let recorder = SetupSession.recorder()
        let clock = WriteTestClock()
        let session = await Extras.onSetUp(recorder, now: clock.now)
        session.showSetupSuggestion()
        let shown = session.setupSuggestion
        session.didEnterBackground()
        clock.advance(by: .seconds(30))
        session.didBecomeActive()
        #expect(session.setupSuggestion == shown)
    }

    @Test func signingOutClearsIt() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        session.showSetupSuggestion()
        await session.signOut()
        #expect(session.screen == .signIn)
        #expect(session.setupSuggestion == nil)
    }

    @Test func leavingTheScreenClearsIt() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        session.showSetupSuggestion()
        session.clearSetupSuggestion()
        #expect(session.setupSuggestion == nil)
    }

    @Test func finishingSetupLeavesNoneBehind() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        _ = try await Extras.setUpWithSuggestion(session)
        #expect(session.setupSuggestion == nil)
        session.showSetupSuggestion()
        #expect(session.setupSuggestion == nil, "the library draws none")
    }

    /// The screen leaving setup by any path clears it, even with no epoch bump.
    @Test func theScreenLeavingSetUpClearsIt() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        let (_, key) = try await Extras.toConfirmWithSuggestion(session)
        await session.saveSetup(typedRecoveryKey: key)
        // Put one back by hand, as a bug might, then leave setup.
        session.setupSuggestion = "fake-left-behind"
        session.openSetUpNotes()
        #expect(session.setupSuggestion == nil)
    }

    @Test func theSuggestionIsNeverSentStoredOrShownInAnError() async throws {
        let recorder = SetupSession.recorder()
        let keychain = MemoryKeychain()
        let defaults = SuiteDefaults()
        recorder.server.add(newAccount())
        let session = AppSession(gateway: recorder.gateway())
        session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))
        await session.start()
        await session.signIn(email: newEmail, password: VectorAccounts.password)
        let (passphrase, key) = try await Extras.toConfirmWithSuggestion(session)
        // A failure on the way, so an error line is shown.
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        await session.saveSetup(typedRecoveryKey: key)
        let error = try #require(session.setupError)
        await session.saveSetup(typedRecoveryKey: key)
        session.openSetUpNotes()
        #expect(session.screen == .unlocked)

        #expect(!error.contains(passphrase))
        #expect(!recorder.allSentText.contains(passphrase))
        #expect(!recorder.requests.contains { $0.headers.values.contains { $0.contains(passphrase) } })
        #expect(keychain.storedKeys.isEmpty)
        let stored = defaults.defaults.dictionaryRepresentation().values.map { "\($0)" }
        #expect(!stored.contains { $0.contains(passphrase) })
        let standard = UserDefaults.standard.dictionaryRepresentation().values.map { "\($0)" }
        #expect(!standard.contains { $0.contains(passphrase) })
        #expect(session.setupSuggestion == nil)
        // It is the account's passphrase now: it unlocks.
        #expect(unlockPath(passphrase, recorder.account(newUserId)) == .vault)
    }

    /// The web's "Another one" does not compare with the last one, and neither does
    /// this. A source that repeats repeats.
    @Test func anotherOneIsAFreshDrawLikeTheWeb() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        session.makeSuggestion = { "fake-same-every-time-draw-here" }
        session.showSetupSuggestion()
        session.anotherSetupSuggestion()
        #expect(session.setupSuggestion == "fake-same-every-time-draw-here")
        var draws = ["fake-first-draw-one-two-three", "fake-second-draw-four-five-six"]
        session.makeSuggestion = { draws.removeFirst() }
        session.anotherSetupSuggestion()
        #expect(session.setupSuggestion == "fake-first-draw-one-two-three")
        session.anotherSetupSuggestion()
        #expect(session.setupSuggestion == "fake-second-draw-four-five-six")
    }

    @Test func whileItPreparesThereIsNoAnotherOne() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        session.showSetupSuggestion()
        let prepare = Task { await session.prepareSetupWithSuggestion() }
        while !session.isWorking { await Task.yield() }
        session.anotherSetupSuggestion()
        session.showSetupSuggestion()
        #expect(session.setupSuggestion == nil)
        await prepare.value
        #expect(session.setupStep == .recoveryKey)
        #expect(session.setupSuggestion == nil)
    }
}

@MainActor
@Suite("Starter notes after setup: where they should not be written", .serialized)
struct StarterNotesSessionShouldNotFireTests {
    @Test func anAccountThatHasAVaultGetsNoneOnUnlock() async throws {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let sync = SeedRecorder(testUser: LowercaseUUID(account.userId))
        recorder.server.add(FakeSupabaseServer.Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: account.metadata))
        let session = AppSession(gateway: recorder.gateway())
        session.attachSync(sync)
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        #expect(sync.isOpen(for: LowercaseUUID(account.userId)!))
        #expect(sync.seeds.isEmpty)
    }

    @Test func anotherDeviceFinishingFirstWritesNone() async throws {
        let recorder = SetupSession.recorder()
        let sync = SeedRecorder()
        let session = await Extras.onSetUp(recorder, sync: sync)
        let (_, key) = try await Extras.toConfirmWithSuggestion(session)
        let other = VectorAccounts.named("migrated").metadata
        recorder.server.changeMetadata(afterSkippingReads: 0, userId: newUserId) { metadata in
            for (field, value) in other { metadata[field] = value }
        }
        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.screen == .locked)
        session.openSetUpNotes()
        #expect(sync.seeds.isEmpty)
    }

    @Test func aLostReplyAndARetrySeedOnce() async throws {
        let recorder = SetupSession.recorder()
        let sync = SeedRecorder()
        let session = await Extras.onSetUp(recorder, sync: sync)
        let (_, key) = try await Extras.toConfirmWithSuggestion(session)
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.setupStep == .confirmRecoveryKey)
        #expect(sync.seeds.isEmpty)
        await session.saveSetup(typedRecoveryKey: key)
        session.openSetUpNotes()
        session.openSetUpNotes()
        #expect(session.screen == .unlocked)
        #expect(sync.seeds.count == 1)
        #expect(recorder.writes.count == 1)
    }

    @Test func aLockOnStepThreeThenAnUnlockSeedsNone() async throws {
        let recorder = SetupSession.recorder()
        let clock = WriteTestClock()
        let sync = SeedRecorder()
        let session = await Extras.onSetUp(recorder, sync: sync, now: clock.now)
        let (passphrase, key) = try await Extras.toConfirmWithSuggestion(session)
        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.setupStep == .done)
        session.didEnterBackground()
        clock.advance(by: AppSession.defaultAutoLockAfter)
        session.didBecomeActive()
        #expect(session.screen == .locked)
        session.openSetUpNotes()
        await session.unlock(passphrase: passphrase)
        #expect(session.screen == .unlocked)
        #expect(sync.seeds.isEmpty)
    }

    /// A second launch, or a second device: the account is set up, so the passphrase
    /// unlocks it and nothing is seeded.
    @Test func aSecondLaunchOrDeviceSeedsNone() async throws {
        let recorder = SetupSession.recorder()
        let firstSync = SeedRecorder()
        let first = await Extras.onSetUp(recorder, sync: firstSync)
        let passphrase = try await Extras.setUpWithSuggestion(first)
        #expect(firstSync.seeds.count == 1)

        let secondSync = SeedRecorder()
        let second = AppSession(gateway: recorder.gateway())
        second.attachSync(secondSync)
        await second.start()
        await second.signIn(email: newEmail, password: VectorAccounts.password)
        #expect(second.screen == .locked)
        second.openSetUpNotes()
        await second.unlock(passphrase: passphrase)
        #expect(second.screen == .unlocked)
        #expect(secondSync.seeds.isEmpty)
    }

    /// Not the test account: no sync opens, so nothing is asked of it, and setup's last
    /// step does not promise starter notes.
    @Test func anotherAccountIsAskedForNothing() async throws {
        let recorder = SetupSession.recorder()
        let sync = SeedRecorder(testUser: LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000005e8"))
        let session = await Extras.onSetUp(recorder, sync: sync)
        #expect(!session.setupWritesStarterNotes)
        _ = try await Extras.setUpWithSuggestion(session)
        #expect(sync.seeds.isEmpty)
    }

    @Test func noSyncAttachedIsAskedForNothing() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder, sync: nil)
        #expect(!session.setupWritesStarterNotes)
        _ = try await Extras.setUpWithSuggestion(session)
        #expect(session.screen == .unlocked)
    }
}

@MainActor
@Suite("Setup with the suggestion and starter notes", .serialized)
struct SetupExtrasTests {
    @Test func theSuggestionSetsTheAccountUpAndTheStarterNotesAreAskedForOnce() async throws {
        let recorder = SetupSession.recorder()
        let sync = SeedRecorder()
        let session = await Extras.onSetUp(recorder, sync: sync)
        #expect(session.setupWritesStarterNotes)
        let passphrase = try await Extras.setUpWithSuggestion(session)
        #expect(PassphrasePolicy.validate(passphrase) == nil)
        #expect(passphrase.split(separator: "-").count == 6)

        let held = try #require(session.keyHolder.keys)
        #expect(sync.seeds.count == 1)
        #expect(sync.seeds.first?.userId.value == newUserId)
        #expect(sync.seeds.first?.keyHex == hex(held))

        // Lock, then the suggestion unlocks it.
        session.lock()
        #expect(session.screen == .locked)
        await session.unlock(passphrase: passphrase)
        #expect(session.screen == .unlocked)
        #expect(sync.seeds.count == 1)
    }

    @Test func typingYourOwnStillWorks() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        session.showSetupSuggestion()
        let own = "Fake own passphrase 5e7"
        await session.prepareSetup(passphrase: own, confirmation: own)
        #expect(session.setupStep == .recoveryKey)
        #expect(session.setupSuggestion == nil)
    }
}

/// Review round on PR 362: the gap between Continue and step 2.
@MainActor
@Suite("Suggested passphrase: the gap between step 1 and step 2", .serialized)
struct SetupSuggestionGapTests {
    /// Runs a Continue with the suggestion, and at every turn of the main actor until it
    /// ends, asks for a suggestion and a second Continue, as the view could.
    /// Run several times: whether the main actor gets a turn inside the gap depends on
    /// timing, so one run can miss it.
    @Test(arguments: 0..<8)
    func noSuggestionIsDrawnAndNoSecondContinueStartsInTheGap(run: Int) async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        session.showSetupSuggestion()
        #expect(session.setupSuggestion != nil)
        var draws = 0
        session.makeSuggestion = {
            draws += 1
            return "fake-drawn-in-the-gap-one-two"
        }
        let own = "Fake own passphrase gap 362"
        var setups: [ObjectIdentifier] = []
        var seen: [String?] = []
        var finished = false
        let first = Task {
            await session.prepareSetupWithSuggestion()
            finished = true
        }
        // From the moment Continue has started.
        while !session.isWorking, !finished { await Task.yield() }
        #expect(session.setupSuggestion == nil)
        var seconds: [Task<Void, Never>] = []
        var openForASecondContinue = 0
        while !finished {
            seen.append(session.setupSuggestion)
            // What the session's own guards would let a second Continue through.
            if session.setupStep == .passphrase, !session.isWorking { openForASecondContinue += 1 }
            if let setup = session.accountSetup, !setups.contains(ObjectIdentifier(setup)) {
                setups.append(ObjectIdentifier(setup))
            }
            session.showSetupSuggestion()
            seconds.append(Task { await session.prepareSetup(passphrase: own, confirmation: own) })
            await Task.yield()
        }
        await first.value
        for task in seconds { await task.value }
        if let setup = session.accountSetup, !setups.contains(ObjectIdentifier(setup)) {
            setups.append(ObjectIdentifier(setup))
        }
        #expect(draws == 0, "a suggestion was drawn after Continue")
        #expect(seen.allSatisfy { $0 == nil }, "a suggestion was held after Continue")
        #expect(openForASecondContinue == 0, "step 1 was open to a second Continue while the first ran")
        #expect(setups.count == 1, "a second Continue started another setup")
        #expect(session.setupStep == .recoveryKey)
        #expect(session.setupSuggestion == nil)
        #expect(!session.isWorking)
    }

    /// Leaving step 1 clears it in the session, with no view to do it.
    @Test func reachingStepTwoClearsAnySuggestionWithoutAView() async throws {
        let recorder = SetupSession.recorder()
        let session = await Extras.onSetUp(recorder)
        let own = "Fake own passphrase gap 362"
        session.showSetupSuggestion()
        await session.prepareSetup(passphrase: own, confirmation: own)
        #expect(session.setupStep == .recoveryKey)
        #expect(session.setupSuggestion == nil)
    }
}
