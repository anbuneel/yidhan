import Foundation
import Testing
@testable import YidhanCore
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
