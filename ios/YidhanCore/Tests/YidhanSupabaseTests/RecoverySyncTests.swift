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

    @Test func cancellingTheRecoveryStartsNothing() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        let sync = OpenRecorder()
        session.attachSync(sync)
        session.cancelRecovery()
        #expect(sync.opened.isEmpty)
    }
}
