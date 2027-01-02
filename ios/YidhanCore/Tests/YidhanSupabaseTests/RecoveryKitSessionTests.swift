import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// Item 185: making and replacing a recovery key in the open app, through the real
// AppSession, the real Supabase store and the recording client. Every secret is fake.

private let migrated = VectorAccounts.named("migrated")

@MainActor
private enum Kit {
    /// Unlocked on an account with no recovery key.
    static func unlocked(_ recorder: Recorder, now: (@MainActor () -> ContinuousClock.Instant)? = nil) async -> AppSession {
        recorder.server.add(migrated)
        let session = now.map { AppSession(gateway: recorder.gateway(), now: $0) } ?? AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: migrated.email, password: VectorAccounts.password)
        await session.unlock(passphrase: migrated.rightPassphrase)
        await session.followUpsFinished()
        #expect(session.screen == .unlocked)
        return session
    }

    static func recorder() -> Recorder { Recorder(policy: MetadataWritePolicy()) }

    /// Opens the kit and goes to the typed-back step. Returns the key shown.
    static func toConfirm(_ session: AppSession) async throws -> String {
        await session.recoveryKit.open(from: .settings)
        #expect(session.recoveryKit.step == .show)
        let key = try #require(session.recoveryKit.recoveryKey)
        session.recoveryKit.keySaved()
        #expect(session.recoveryKit.step == .confirm)
        return key
    }

    /// Makes one from start to end.
    static func make(_ session: AppSession) async throws -> String {
        let key = try await toConfirm(session)
        await session.recoveryKit.save(typed: key)
        #expect(session.recoveryKit.place == nil)
        return key
    }

    static func wrap(_ recorder: Recorder) -> JSONValue? {
        recorder.account(migrated.userId).metadata["vault"]?.objectValue?["recoveryWrap"]
    }

    static func setWrap(_ recorder: Recorder, _ wrap: JSONValue?) {
        recorder.server.changeRecords(userId: migrated.userId) { records in
            guard var vault = records["vault"]?.objectValue else { return }
            vault["recoveryWrap"] = wrap
            records["vault"] = .object(vault)
        }
    }

    static func expectClosed(_ kit: RecoveryKitModel) {
        #expect(kit.place == nil)
        #expect(kit.recoveryKey == nil)
        #expect(kit.kit == nil)
        #expect(kit.error == nil)
    }
}

@MainActor
@Suite("A recovery key in the open app: what must not happen", .serialized)
struct RecoveryKitSessionShouldNotFireTests {
    @Test func nothingOpensOutsideTheOpenLibrary() async throws {
        let recorder = Kit.recorder()
        let session = await WriteSession.signedIn(migrated, recorder: recorder)
        await session.recoveryKit.open(from: .settings)
        Kit.expectClosed(session.recoveryKit)

        let setUp = await SetupSession.onSetUp(SetupSession.recorder())
        await setUp.recoveryKit.open(from: .library)
        Kit.expectClosed(setUp.recoveryKit)

        let recovery = await WriteSession.inRecovery(recorder: Kit.recorder())
        await recovery.recoveryKit.open(from: .settings)
        Kit.expectClosed(recovery.recoveryKit)
    }

    @Test func nothingIsWrittenBeforeTheKeyIsTypedBack() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        let key = try await Kit.toConfirm(session)
        var wrong = Array(key)
        wrong[0] = wrong[0] == "A" ? "B" : "A"
        await session.recoveryKit.save(typed: String(wrong))
        #expect(session.recoveryKit.step == .confirm)
        #expect(session.recoveryKit.error == SetupCopy.keyNotMatchingYet)
        session.recoveryKit.close()
        Kit.expectClosed(session.recoveryKit)
        #expect(recorder.writes.isEmpty)
        #expect(session.recoveryKeyState == .absent)
    }

    /// Another device made one since this phone last read the account. It is not replaced
    /// by surprise, and "Try again" cannot turn into a replace.
    @Test(arguments: [RecoveryKitModel.Place.settings, .library])
    func aKeyMadeElsewhereIsNotReplacedUnasked(place: RecoveryKitModel.Place) async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        #expect(session.recoveryKeyState == .absent)
        let theirs = VectorProcedures.recoveryAccount.metadata["vault"]?.objectValue?["recoveryWrap"]
        Kit.setWrap(recorder, theirs)
        await session.recoveryKit.open(from: place)
        #expect(session.recoveryKit.step == .failed)
        #expect(session.recoveryKit.error == RecoveryKitCopy.exists)
        #expect(!session.recoveryKit.canTryAgain)
        await session.recoveryKit.tryAgain()
        #expect(session.recoveryKit.step == .failed)
        #expect(session.recoveryKeyState == .present)
        #expect(recorder.writes.isEmpty)
    }

    /// The library's line never replaces a key, even when the phone knows of one.
    @Test func theLibraryNeverReplaces() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        _ = try await Kit.make(session)
        #expect(session.recoveryKeyState == .present)
        await session.recoveryKit.open(from: .library)
        #expect(session.recoveryKit.error == RecoveryKitCopy.exists)
        #expect(recorder.writes.count == 1)
    }

    @Test(arguments: [JSONValue.object(["version": .integer(99)]), .object([:]), .string("damaged")])
    func anUnreadableWrapIsNeverWrittenOver(wrap: JSONValue) async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        Kit.setWrap(recorder, wrap)
        await session.refreshRecoveryKeyState()
        #expect(session.recoveryKeyState == .unreadable)
        await session.recoveryKit.open(from: .settings)
        #expect(session.recoveryKit.step == .failed)
        #expect(session.recoveryKit.error == RecoveryKitCopy.unreadable)
        #expect(recorder.writes.isEmpty)
        #expect(SupabaseMetadataStore.storedEqual(Kit.wrap(recorder), wrap))
    }

    @Test func aChangeElsewhereWhileTheKeyIsOnScreenStopsTheSave() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        let key = try await Kit.toConfirm(session)
        let theirs = VectorProcedures.recoveryAccount.metadata["vault"]?.objectValue?["recoveryWrap"]
        Kit.setWrap(recorder, theirs)
        await session.recoveryKit.save(typed: key)
        #expect(session.recoveryKit.step == .confirm)
        #expect(session.recoveryKit.error == RecoveryKitCopy.changed)
        #expect(recorder.writes.isEmpty)
        #expect(SupabaseMetadataStore.storedEqual(Kit.wrap(recorder), theirs))
    }

    @Test func offlineMakesNoKeyAndTryingAgainLaterDoes() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        recorder.server.fail(everyRequestWith: .notConnectedToInternet)
        await session.recoveryKit.open(from: .settings)
        #expect(session.recoveryKit.step == .failed)
        #expect(session.recoveryKit.error == RecoveryKitCopy.offline)
        #expect(session.recoveryKit.recoveryKey == nil)
        recorder.server.fail(everyRequestWith: nil)
        await session.recoveryKit.tryAgain()
        #expect(session.recoveryKit.step == .show)
    }

    enum Exit: String, CaseIterable { case lock, autoLock, signOut }

    /// 0: the save's own read, before the write. 1: the read-back, after it.
    @Test(arguments: Exit.allCases, [0, 1])
    func aLockOrSignOutMidSaveClearsTheKeyAndShowsNothing(exit: Exit, heldRead: Int) async throws {
        let recorder = Kit.recorder()
        let clock = WriteTestClock()
        let session = await Kit.unlocked(recorder, now: clock.now)
        let key = try await Kit.toConfirm(session)
        let kit = try #require(session.recoveryKit.kit)
        let held = HeldReply()
        recorder.server.holdAccountRead(afterSkipping: heldRead, held)
        let save = Task { await session.recoveryKit.save(typed: key) }
        await held.untilArrived()
        // Cancel does nothing while it saves: that key may be the one that works.
        session.recoveryKit.close()
        #expect(session.recoveryKit.step == .saving)
        switch exit {
        case .lock: session.lock()
        case .autoLock:
            session.didEnterBackground()
            clock.advance(by: AppSession.defaultAutoLockAfter)
            session.didBecomeActive()
        case .signOut: await session.signOut()
        }
        Kit.expectClosed(session.recoveryKit)
        held.open()
        await save.value
        Kit.expectClosed(session.recoveryKit)
        #expect(!session.recoveryKit.savedKey)
        #expect(recorder.writes.count == heldRead)
        #expect(session.screen == (exit == .signOut ? .signIn : .locked))
        #expect(await kit.master.isWiped)
        #expect(await kit.recoveryKey.isWiped)
    }

    @Test func aLockWhileItIsMadeShowsNoKey() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        let held = HeldReply()
        recorder.server.holdNextAccountRead(held)
        let open = Task { await session.recoveryKit.open(from: .settings) }
        await held.untilArrived()
        session.lock()
        held.open()
        await open.value
        Kit.expectClosed(session.recoveryKit)
        #expect(session.screen == .locked)
    }

    /// A read that began before the key was saved must not say there is none.
    @Test func anOlderReadDoesNotBringTheReminderBack() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        let key = try await Kit.toConfirm(session)
        let held = HeldReply()
        recorder.server.holdNextAccountRead(held)
        let refresh = Task { await session.refreshRecoveryKeyState() }
        await held.untilArrived()
        // The held read now fails as an old answer would arrive: after the save.
        await session.recoveryKit.save(typed: key)
        #expect(session.recoveryKeyState == .present)
        Kit.setWrap(recorder, nil)
        held.open()
        await refresh.value
        #expect(session.recoveryKeyState == .present)
    }

    @Test func aBuildTooOldToWriteMakesNoKey() async throws {
        let recorder = Kit.recorder()
        recorder.server.add(migrated)
        let gate = ClientVersionGate()
        let session = AppSession(gateway: recorder.gateway(), clientVersionGate: gate)
        await session.start()
        await session.signIn(email: migrated.email, password: VectorAccounts.password)
        await session.unlock(passphrase: migrated.rightPassphrase)
        await session.followUpsFinished()
        recorder.server.setRows([.object(["min_ios_version": .integer(9999)])], table: "schema_version", userId: migrated.userId)
        await session.recoveryKit.open(from: .settings)
        #expect(session.recoveryKit.step == .failed)
        #expect(session.recoveryKit.error == RecoveryKitCopy.clientOutdated)
        #expect(recorder.writes.isEmpty)
    }

    @Test func theKeyIsNeverSentOrShownInAnError() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        let key = try await Kit.toConfirm(session)
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        await session.recoveryKit.save(typed: key)
        let error = try #require(session.recoveryKit.error)
        #expect(error == RecoveryKitCopy.mayNotHaveSaved)
        for secret in [key, key.replacingOccurrences(of: "-", with: "")] {
            #expect(!error.contains(secret))
            #expect(!recorder.allSentText.contains(secret))
        }
    }
}

@MainActor
@Suite("A recovery key in the open app", .serialized)
struct RecoveryKitSessionTests {
    @Test func itIsSavedInOneWriteAndOpensTheVault() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        #expect(session.recoveryKeyState == .absent)
        let before = recorder.account(migrated.userId).metadata
        let key = try await Kit.make(session)
        #expect(session.recoveryKit.savedKey)
        #expect(session.recoveryKeyState == .present)
        #expect(session.hasRecoveryKey)
        #expect(session.screen == .unlocked)
        #expect(!session.keyHolder.isEmpty)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.writes.count == 1)
        #expect(recorder.changedFields(from: before) == [["vault"]])
        let after = recorder.account(migrated.userId)
        #expect(await recoveryKeyOpens(key, after))
        #expect(unlockPath(migrated.rightPassphrase, after) == .vault)
    }

    @Test func aNewOneReplacesTheOldOneOnceSaved() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        let first = try await Kit.make(session)
        let second = try await Kit.toConfirm(session)
        #expect(session.recoveryKit.replacesKey)
        #expect(await recoveryKeyOpens(first, recorder.account(migrated.userId)), "until the new one is saved")
        await session.recoveryKit.save(typed: second)
        let after = recorder.account(migrated.userId)
        #expect(await recoveryKeyOpens(second, after))
        #expect(!(await recoveryKeyOpens(first, after)))
        #expect(recorder.writes.count == 2)
    }

    @Test func aLostAnswerIsRetriedWithTheSameKeyAndNoSecondWrite() async throws {
        let recorder = Kit.recorder()
        let session = await Kit.unlocked(recorder)
        let key = try await Kit.toConfirm(session)
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        await session.recoveryKit.save(typed: key)
        #expect(session.recoveryKit.error == RecoveryKitCopy.mayNotHaveSaved)
        // Offline after a write went out: still never "Nothing has changed".
        recorder.server.fail(everyRequestWith: .notConnectedToInternet)
        await session.recoveryKit.save(typed: key)
        #expect(session.recoveryKit.error == RecoveryKitCopy.mayNotHaveSaved)
        recorder.server.fail(everyRequestWith: nil)
        #expect(session.recoveryKit.recoveryKey == key)
        await session.recoveryKit.save(typed: key)
        #expect(session.recoveryKit.place == nil)
        #expect(recorder.writes.count == 1)
        #expect(await recoveryKeyOpens(key, recorder.account(migrated.userId)))
    }

    @Test func theStateFollowsAMigration() async throws {
        let account = VectorAccounts.named("unmigrated")
        let session = await WriteSession.signedIn(account, recorder: Kit.recorder())
        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
        #expect(session.recoveryKeyState == .absent)
    }

    /// The account had no vault at sign-in. The unlock's migration makes one, and the key
    /// waits for it.
    @Test func itWaitsForAMigrationThisUnlockStarted() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Kit.recorder()
        let session = await WriteSession.signedIn(account, recorder: recorder)
        #expect(session.recoveryKeyState == .notReady)
        await session.unlock(passphrase: account.rightPassphrase)
        await session.recoveryKit.open(from: .settings)
        #expect(session.recoveryKit.step == .show)
        let key = try #require(session.recoveryKit.recoveryKey)
        session.recoveryKit.keySaved()
        await session.recoveryKit.save(typed: key)
        #expect(await recoveryKeyOpens(key, recorder.account(account.userId)))
        #expect(unlockPath(account.rightPassphrase, recorder.account(account.userId)) == .vault)
    }

    @Test func aSetupWithNoKeyCanMakeOneStraightAfter() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        session.showSetupSuggestion()
        let passphrase = try #require(session.setupSuggestion)
        await session.prepareSetupWithSuggestion()
        let words = passphrase.split(separator: "-").map(String.init)
        await session.saveSetup(typedWords: try #require(session.setupWordPositions).map { words[$0] })
        #expect(session.screen == .unlocked)
        let userId = try #require(session.user?.id.value)
        let key = try await Kit.make(session)
        #expect(await recoveryKeyOpens(key, recorder.account(userId)))
        #expect(unlockPath(passphrase, recorder.account(userId)) == .vault)
    }
}

@Suite("The recovery-key reminder")
struct RecoveryReminderTests {
    @Test(arguments: [RecoveryKeyState.unknown, .notReady, .present, .unreadable])
    func itShowsOnlyWhenThereIsSurelyNoKey(state: RecoveryKeyState) {
        #expect(!RecoveryReminder.isDue(state: state, notes: 50, isOutdated: false, isDismissed: false))
    }

    @Test func itNeedsFiveNotesAnUpToDateAppAndNoNotNow() {
        #expect(RecoveryReminder.isDue(state: .absent, notes: 5, isOutdated: false, isDismissed: false))
        #expect(!RecoveryReminder.isDue(state: .absent, notes: 4, isOutdated: false, isDismissed: false))
        #expect(!RecoveryReminder.isDue(state: .absent, notes: 5, isOutdated: true, isDismissed: false))
        #expect(!RecoveryReminder.isDue(state: .absent, notes: 5, isOutdated: false, isDismissed: true))
    }

    @MainActor
    @Test func notNowIsKeptForThatAccountOnly() {
        let defaults = SuiteDefaults()
        let one = LowercaseUUID("0a0b0c0d-1111-4222-8333-000000000185")!
        let two = LowercaseUUID("0a0b0c0d-1111-4222-8333-000000000186")!
        AppSettings(defaults: defaults.defaults).dismissRecoveryReminder(for: one)
        let later = AppSettings(defaults: defaults.defaults)
        #expect(later.isRecoveryReminderDismissed(for: one))
        #expect(!later.isRecoveryReminderDismissed(for: two))
    }

    @Test func settingsOfferNothingItCannotDo() {
        #expect(RecoveryKitCopy.action(.absent, isOutdated: false) == RecoveryKitCopy.make)
        #expect(RecoveryKitCopy.action(.present, isOutdated: false) == RecoveryKitCopy.makeNew)
        for state in [RecoveryKeyState.unknown, .notReady, .unreadable] {
            #expect(RecoveryKitCopy.action(state, isOutdated: false) == nil)
        }
        #expect(RecoveryKitCopy.action(.absent, isOutdated: true) == nil)
    }
}
