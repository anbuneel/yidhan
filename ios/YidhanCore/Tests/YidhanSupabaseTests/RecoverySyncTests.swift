import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-5: a recovery-key unlock holds its keys back until the new passphrase is saved, so
// no sync starts before then.

@MainActor
private final class OpenRecorder: SessionSync {
    var opened: [LowercaseUUID] = []
    var onLocalChange: (@MainActor () -> Void)?
    var onSessionRefused: (@MainActor () -> Void)?
    func vaultOpened(userId: LowercaseUUID, keyHolder: VaultKeyHolder) -> Bool {
        opened.append(userId)
        return false
    }
    func vaultClosing() {}
    func clearLocalData() {}
    func appBecameActive() {}
    func appEnteredBackground() {}
    func isOpen(for userId: LowercaseUUID) -> Bool { false }
    func localLibrary(keys: MasterKey, userId: LowercaseUUID, refresh: Bool) async -> Result<[LibraryNote], LibraryFailure> { .failure(.server) }
}

@MainActor
@Suite("Sync and the recovery-key unlock", .serialized)
struct RecoverySyncTests {
    @Test func noSyncStartsUntilTheNewPassphraseIsSaved() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        let sync = OpenRecorder()
        session.attachSync(sync)
        session.sceneDidChange(to: .background)
        session.sceneDidChange(to: .active)
        await session.loadLibrary()
        #expect(session.screen == .newPassphrase)
        #expect(sync.opened.isEmpty, "the keys are held back: nothing may sync")

        await session.saveNewPassphrase("Fake ios passphrase 05", confirmation: "Fake ios passphrase 05")
        #expect(session.screen == .unlocked)
        #expect(sync.opened.map(\.value) == [VectorProcedures.recoveryAccount.userId])
    }

    @Test func accountSetupStartsSyncOnlyWhenTheNotesOpen() async throws {
        let recorder = SetupSession.recorder()
        let session = await SetupSession.onSetUp(recorder)
        let sync = OpenRecorder()
        session.attachSync(sync)
        let key = try await SetupSession.toConfirm(session)
        session.sceneDidChange(to: .background)
        session.sceneDidChange(to: .active)
        await session.saveSetup(typedRecoveryKey: key)
        #expect(session.screen == .setUp)
        await session.loadLibrary()
        #expect(sync.opened.isEmpty, "nothing syncs while the screen is .setUp")

        session.openSetUpNotes()
        #expect(session.screen == .unlocked)
        #expect(sync.opened.count == 1, "the setup's keys are an unlock: sync starts")
    }

    @Test func cancellingTheRecoveryStartsNothing() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        let sync = OpenRecorder()
        session.attachSync(sync)
        session.cancelRecovery()
        #expect(sync.opened.isEmpty)
    }
}

/// A sync with a real local database on disk holding one queued write. Its clear runs
/// the real deletion, as `NoteSyncHost.clearLocalData` does.
@MainActor
private final class DiskSync: SessionSync {
    static let user = LowercaseUUID("0a0b0c0d-1111-4222-8333-0000000168a5")!
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("deletion-sync-\(UUID().uuidString)", isDirectory: true)
    var clears = 0
    var closings = 0
    var onLocalChange: (@MainActor () -> Void)?
    var onSessionRefused: (@MainActor () -> Void)?

    init() throws {
        let store = try LocalNoteDatabase.open(userId: Self.user, testAccount: TestAccountSetting(userId: Self.user), directory: directory)
        try store.enqueue(.create, entityType: .tag, entityId: UUID().uuidString.lowercased(), payload: #"{"name":"Fake","color":"gold"}"#, at: Date())
        try store.close()
    }

    func queuedWrites() throws -> Int {
        guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
        let store = try LocalNoteDatabase.open(userId: Self.user, testAccount: TestAccountSetting(userId: Self.user), directory: directory)
        defer { try? store.close() }
        return try store.queueEntries().count
    }

    func vaultOpened(userId: LowercaseUUID, keyHolder: VaultKeyHolder) -> Bool { false }
    func vaultClosing() { closings += 1 }
    func clearLocalData() {
        clears += 1
        try? LocalNoteDatabase.deleteAllLocalData(directory: directory)
    }
    func appBecameActive() {}
    func appEnteredBackground() {}
    func isOpen(for userId: LowercaseUUID) -> Bool { false }
    func localLibrary(keys: MasterKey, userId: LowercaseUUID, refresh: Bool) async -> Result<[LibraryNote], LibraryFailure> { .failure(.server) }
}

private struct RefusingDeletion: AccountDeletionGateway {
    func identity(for userId: LowercaseUUID) async throws -> DeletionIdentity { throw AuthGatewayError.sessionRejected }
    func deletionStatus(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? { throw AuthGatewayError.sessionRejected }
    func confirm(password: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation { throw AuthGatewayError.sessionRejected }
    func sendCode(for userId: LowercaseUUID) async throws { throw AuthGatewayError.sessionRejected }
    func confirm(code: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation { throw AuthGatewayError.sessionRejected }
    func requestDeletion(with confirmation: DeletionConfirmation) async throws -> AccountDeletionStatus { throw AuthGatewayError.sessionRejected }
    func cancelDeletion(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? { throw AuthGatewayError.sessionRejected }
}

@MainActor
@Suite("Sync and the deletion flow", .serialized)
struct DeletionSyncTests {
    @Test func aSessionRefusedInsideTheDeletionFlowKeepsQueuedWorkOnDisk() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        let sync = try DiskSync()
        defer { try? FileManager.default.removeItem(at: sync.directory) }
        session.attachSync(sync)
        #expect(try sync.queuedWrites() == 1)
        let model = AccountDeletionModel(gateway: RefusingDeletion())
        model.session = session
        await model.begin()
        #expect(session.screen == .signIn)
        #expect(session.keyHolder.isEmpty)
        #expect(sync.closings > 0, "sync stopped")
        #expect(sync.clears == 0, "a refusal deleted the local database")
        #expect(try sync.queuedWrites() == 1, "queued work was lost")
    }

    @Test func continuingToLetGoIsTheReadersSignOutAndClears() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        let sync = try DiskSync()
        defer { try? FileManager.default.removeItem(at: sync.directory) }
        session.attachSync(sync)
        let model = AccountDeletionModel(gateway: RefusingDeletion())
        model.session = session
        await model.continueLettingGo()
        #expect(session.screen == .signIn)
        #expect(sync.clears == 1)
        #expect(try sync.queuedWrites() == 0)
    }
}
