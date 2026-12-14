import Foundation
import Testing
@testable import YidhanCore

// 168-5: what AppSession tells the sync engine's owner, and when. The owner here is a
// fake that records the calls; `NoteSyncHostTests` (YidhanStoreTests) runs the real one.
// The cases where sync must NOT start come first.

/// Records every call, with what the key holder held at that moment.
@MainActor
final class RecordingSync: SessionSync {
    enum Call: Equatable {
        case opened(LowercaseUUID)
        /// `keyHeld`: whether the key holder still held a key when the call came.
        case closing(keyHeld: Bool)
        case cleared
        case active
        case background
        case library(refresh: Bool)
        case unsentAsked(LowercaseUUID)
    }

    private(set) var calls: [Call] = []
    var open: LowercaseUUID?
    var libraryAnswer: Result<[LibraryNote], LibraryFailure> = .success([])
    weak var keyHolder: VaultKeyHolder?
    var onLocalChange: (@MainActor () -> Void)?
    var onSessionRefused: (@MainActor () -> Void)?
    /// Opens only for this user, as the real owner opens only for the test account.
    var testUser: LowercaseUUID?

    func vaultOpened(userId: LowercaseUUID, keyHolder: VaultKeyHolder) -> Bool {
        calls.append(.opened(userId))
        self.keyHolder = keyHolder
        guard userId == testUser else { return false }
        open = userId
        return true
    }

    func vaultClosing() {
        calls.append(.closing(keyHeld: keyHolder?.keys != nil))
        open = nil
    }

    func clearLocalData() { calls.append(.cleared) }
    func appBecameActive() { calls.append(.active) }
    func appEnteredBackground() { calls.append(.background) }
    func isOpen(for userId: LowercaseUUID) -> Bool { open == userId }

    func localLibrary(keys: MasterKey, userId: LowercaseUUID, refresh: Bool) async -> Result<[LibraryNote], LibraryFailure> {
        calls.append(.library(refresh: refresh))
        return libraryAnswer
    }

    /// What `unsentWork` answers, by user. Missing: nothing.
    var unsent: [LowercaseUUID: UnsentWork] = [:]
    func unsentWork(for userId: LowercaseUUID) -> UnsentWork {
        calls.append(.unsentAsked(userId))
        return unsent[userId] ?? .nothing
    }

    var opens: Int { calls.filter { if case .opened = $0 { true } else { false } }.count }
    var clears: Int { calls.filter { $0 == .cleared }.count }
}

@MainActor
@Suite("Sync lifecycle: where it should not fire", .serialized)
struct SessionSyncShouldNotFireTests {
    private func harness(_ names: [String] = ["migrated"]) -> (SessionHarness, RecordingSync) {
        let harness = SessionHarness(accounts: names)
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        return (harness, sync)
    }

    /// No signed-in user: the owner is never asked to open anything, so no database and
    /// no engine, whatever the editing switch says. Then a sign-out asks for nothing more.
    @Test func nobodySignedInStartsNothing() async {
        let (harness, sync) = harness()
        await harness.session.start()
        #expect(harness.session.screen == .signIn)
        harness.session.sceneDidChange(to: .background)
        harness.session.sceneDidChange(to: .active)
        await harness.session.loadLibrary()
        #expect(sync.opens == 0)
        await harness.signInAndUnlock("migrated")
        let opens = sync.opens
        await harness.session.signOut()
        harness.session.sceneDidChange(to: .background)
        harness.session.sceneDidChange(to: .active)
        await harness.session.loadLibrary()
        #expect(sync.opens == opens)
    }

    @Test func nothingStartsBeforeUnlockOrWhileLocked() async {
        let (harness, sync) = harness()
        await harness.signIn("migrated")
        #expect(harness.session.screen == .locked)
        harness.session.sceneDidChange(to: .background)
        harness.session.sceneDidChange(to: .active)
        await harness.session.loadLibrary()
        #expect(sync.opens == 0)
        #expect(!sync.calls.contains(.library(refresh: false)))
    }

    @Test func aWrongPassphraseStartsNothing() async {
        let (harness, sync) = harness()
        await harness.signIn("migrated")
        await harness.session.unlock(passphrase: harness.account("migrated").wrongPassphrase)
        #expect(harness.session.screen == .locked)
        #expect(sync.opens == 0)
    }

    @Test func lockStopsSyncAfterTheKeyIsWipedAndKeepsTheDatabase() async {
        let (harness, sync) = harness()
        await harness.signInAndUnlock("migrated")
        let clears = sync.clears
        harness.session.lock()
        // The real owner's engine stops in the key holder's will-clear observer, before
        // the wipe; `vaultClosing` comes after it and closes whatever is left.
        #expect(sync.calls.last == .closing(keyHeld: false))
        #expect(sync.clears == clears, "a lock keeps the local database")
    }

    @Test func autoLockStopsSyncAndKeepsTheDatabase() async {
        let (harness, sync) = harness()
        await harness.signInAndUnlock("migrated")
        let clears = sync.clears
        harness.session.sceneDidChange(to: .background)
        harness.clock.advance(by: AppSession.defaultAutoLockAfter)
        harness.session.sceneDidChange(to: .active)
        #expect(harness.session.screen == .locked)
        // The auto-lock closes the sync before the foreground call, so no sync starts.
        let closing = sync.calls.lastIndex(of: .closing(keyHeld: false))
        let active = sync.calls.lastIndex(of: .active)
        #expect(closing != nil && active != nil && closing! < active!)
        #expect(sync.clears == clears)
    }

    @Test func aFaceIDUnlockDecidedOfflineStartsNothingUntilVerified() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.enrolAndAutoLock("migrated")
        let opensBefore = sync.opens
        harness.gateway.reads(.network)
        await harness.session.unlockWithBiometrics()
        #expect(harness.session.screen == .unlocked)
        #expect(sync.opens == opensBefore, "offline: not verified, so no sync")

        // Still offline: the library's check fails, and still nothing starts.
        await harness.session.loadLibrary()
        #expect(sync.opens == opensBefore)

        // Back online: the check passes, and sync starts.
        harness.gateway.reads(.answer)
        await harness.session.loadLibrary()
        #expect(sync.opens == opensBefore + 1)
    }

    @Test func aStaleOfflineFaceIDUnlockNeverStartsSync() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.enrolAndAutoLock("migrated")
        let opensBefore = sync.opens
        harness.gateway.reads(.network)
        await harness.session.unlockWithBiometrics()
        // The key check version moved on the server meanwhile: the key is stale.
        setVaultField(harness.store("migrated"), "keyCheckVersion", .integer(2))
        harness.gateway.reads(.answer)
        await harness.session.loadLibrary()
        #expect(harness.session.screen == .locked)
        #expect(sync.opens == opensBefore)
    }

    @Test func noSyncForTheAccountMeansTheReadOnlyPullAsBefore() async {
        let (harness, sync) = harness()
        // `testUser` is nil: the owner opens nothing for this account.
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(sync.opens == 1)
        #expect(!sync.calls.contains(.library(refresh: false)))
        #expect(harness.puller.pullCount == 1)
    }

    @Test func aLateLocalChangeAfterLockLoadsNothing() async {
        let (harness, sync) = harness()
        sync.testUser = harness.stores["migrated"]!.userId
        await harness.signInAndUnlock("migrated")
        let onChange = sync.onLocalChange
        harness.session.lock()
        onChange?()
        await Task.yield()
        #expect(harness.session.library.state == .idle)
        #expect(!sync.calls.contains(.library(refresh: false)))
    }

    @Test func aRefusalReportedAfterSignOutChangesNothing() async {
        let (harness, sync) = harness()
        await harness.signInAndUnlock("migrated")
        let refused = sync.onSessionRefused
        await harness.session.signOut()
        let clears = sync.clears
        refused?()
        #expect(harness.session.screen == .signIn)
        #expect(sync.clears == clears)
    }
}

@MainActor
@Suite("Sync lifecycle", .serialized)
struct SessionSyncTests {
    @Test func aPassphraseUnlockStartsSyncWithTheKeyHeld() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        let userId = harness.stores["migrated"]!.userId
        #expect(sync.calls.contains(.opened(userId)))
        #expect(sync.keyHolder === harness.session.keyHolder)
    }

    @Test func signOutStopsThenClearsTheLocalData() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        await harness.session.signOut()
        let closing = try #require(sync.calls.lastIndex(of: .closing(keyHeld: false)))
        let cleared = try #require(sync.calls.lastIndex(of: .cleared))
        #expect(closing < cleared, "the web's two steps: sync state, then the database")
    }

    @Test func aRefusedSessionStopsSyncButKeepsTheLocalData() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        let clears = sync.clears
        sync.onSessionRefused?()
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(sync.calls.last == .closing(keyHeld: false) || sync.calls.contains(.closing(keyHeld: false)))
        #expect(sync.clears == clears, "unsent words may be in it; only sign-out deletes")
    }

    @Test func aLaunchWithNobodySignedInKeepsTheLocalData() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.session.start()
        #expect(harness.session.screen == .signIn)
        #expect(sync.clears == 0)
    }

    @Test func theLibraryReadsTheLocalStoreForAnAccountWithSync() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        sync.testUser = harness.stores["migrated"]!.userId
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        #expect(sync.calls.contains(.library(refresh: false)))
        #expect(harness.puller.pullCount == 0, "no read-only pull for the test account")
        #expect(harness.session.library.state == .loaded(notes: [], refreshFailure: nil))

        // Pull to refresh asks for a sync first.
        await harness.session.loadLibrary()
        #expect(sync.calls.last == .library(refresh: true))
    }

    /// PR 363 review: the first sync failed, so the library shows a failure. Retry and a
    /// pull from that screen must sync again: the owner (`NoteSyncHost.localLibrary`)
    /// runs a sync only when asked to refresh, and its first sync has already finished.
    @Test func retryFromAFailedLibraryAsksForASync() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        sync.testUser = harness.stores["migrated"]!.userId
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        sync.libraryAnswer = .failure(.offline)
        await harness.session.loadLibrary()
        #expect(harness.session.library.state == .failed(.offline))

        // The server is back, but only a sync finds out.
        sync.libraryAnswer = .success([])
        await harness.session.loadLibrary()
        #expect(sync.calls.last == .library(refresh: true))
        #expect(harness.session.library.state == .loaded(notes: [], refreshFailure: nil))
    }

    @Test func retryFromUnsafeDataStillFailsClosed() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        sync.testUser = harness.stores["migrated"]!.userId
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        sync.libraryAnswer = .failure(.unsafeData)
        await harness.session.loadLibrary()
        await harness.session.loadLibrary()
        #expect(sync.calls.last == .library(refresh: true))
        #expect(harness.session.library.state == .failed(.unsafeData))
    }

    @Test func aLocalChangeReloadsTheLibraryWithoutASync() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        sync.testUser = harness.stores["migrated"]!.userId
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        await harness.session.loadLibrary()
        let before = sync.calls.count
        sync.onLocalChange?()
        for _ in 0..<20 where sync.calls.count == before { await Task.yield() }
        #expect(sync.calls.last == .library(refresh: false))
    }

    @Test func scenePhasesReachTheOwner() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        harness.session.sceneDidChange(to: .background)
        harness.session.sceneDidChange(to: .active)
        #expect(Array(sync.calls.suffix(2)) == [.background, .active])
    }
}
