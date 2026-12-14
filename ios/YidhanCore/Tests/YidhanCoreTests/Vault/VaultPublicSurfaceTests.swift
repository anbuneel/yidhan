import Foundation
import Testing
// Not `@testable`. This file sees YidhanCore as the app does: public API only. The
// internal key bytes, the builders and the IV parameters do not compile here.
import YidhanCore

/// The vault as milestones 166 and 169 will call it, through the public API alone.
///
/// A recovery-key unlock must not let a note be read before the new passphrase is
/// saved. The compiler enforces that: `PendingRecovery` has no public member that gives
/// up a key, so the only path from a recovery key to `NoteCipher` is `setPassphrase`.
/// This test walks that path and shows there is nothing to decrypt with on the way.
@Suite("Vault: the public surface")
struct VaultPublicSurfaceTests {
    @Test func recoveryKeysReachNoteDecryptionOnlyThroughTheRewrap() async throws {
        let vectors = Fixtures.web.vault
        let reset = vectors.procedure("recovery-reset")
        let userId = uuid(reset.userId)
        let oldPassphrase = try #require(reset.oldPassphrase)
        let account = AccountMetadata(userId: userId, metadata: reset.before)
        let store = FakeAccountStore(userId: userId, metadata: reset.before)

        // A note written while the account was unlocked with its passphrase.
        guard case .unlocked(let unlocked) = try PassphraseUnlock.unlock(passphrase: oldPassphrase, account: account) else {
            Issue.record("the account did not unlock")
            return
        }
        let noteId = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0010")
        let sealed = try NoteCipher.encrypt(try ValidatedNote(title: "A fake note", content: "<p>Held back.</p>"), noteId: noteId, userId: userId, keys: unlocked.keys)
        let fields = StoredNoteFields(title: "", content: "", encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash)

        // The passphrase is forgotten. The recovery key opens the vault.
        guard case .opened(let pending) = try await RecoveryUnlock.unlock(recoveryKeyText: reset.recoveryKey, cached: account, reader: store) else {
            Issue.record("the recovery key did not open the vault")
            return
        }
        // `pending` is all there is. It has `setPassphrase` and `discard`. There is no
        // key in hand to pass to `NoteCipher.read`, and nothing has been written.
        #expect(store.writes.isEmpty)

        // A refused passphrase leaves it that way.
        await #expect(throws: PassphrasePolicy.Violation.tooShort) {
            try await pending.setPassphrase("too short", store: store)
        }
        #expect(store.writes.isEmpty)

        // The re-wrap is stored and read back. Only now are there keys.
        let keys = try await pending.setPassphrase("Fake swift passphrase 09", store: store)
        #expect(store.writes.count == 1)
        let read = try NoteCipher.read(fields, noteId: noteId, userId: userId, key: try keys.encryptionKey)
        #expect(!read.decryptionFailed)
        #expect(read.title == "A fake note")
    }

    @Test func aReadOnlySessionUnlocksThroughAReaderAndGetsNoStore() async throws {
        // What 166 does: sign in, read the account, unlock. The unlock is given a value
        // whose type has no write method.
        let account = Fixtures.web.vault.account("unmigrated-v1-key-check")
        let store = account.store
        let reader: any AccountMetadataReader = ReadOnlyView(store: store)
        guard case .unlocked(let unlocked) = try await PassphraseUnlock.unlock(passphrase: account.rightPassphrase, reader: reader) else {
            Issue.record("the account did not unlock")
            return
        }
        // The follow-ups are there to be ignored. Running one needs an
        // `AccountMetadataStore`, which this session was never given.
        #expect(unlocked.followUp.migration != nil)
        #expect(unlocked.followUp.legacyKeyCheckUpgrade != nil)
        #expect(unlocked.path == .legacy)
        #expect(store.writes.isEmpty)
    }

    @Test func setupAndRecoveryThroughThePublicAPI() async throws {
        let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
        let store = FakeAccountStore(userId: userId, metadata: [:])

        // No account can be set up with a passphrase the policy refuses.
        #expect(throws: PassphrasePolicy.Violation.tooFewCharacterClasses) {
            try AccountSetup.prepare(passphrase: "abcdefghijkl", userId: userId)
        }

        let setup = try AccountSetup.prepare(passphrase: "fake swift setup passphrase 10", userId: userId)
        let recoveryKeyText = await setup.recoveryKeyText
        #expect(RecoveryKey(text: recoveryKeyText) != nil)
        #expect(RecoveryKey.textsMatch(recoveryKeyText, recoveryKeyText.lowercased()))
        let keys = try await setup.commit(store: store)

        let account = try await store.readAccount()
        guard case .unlocked(let unlocked) = try PassphraseUnlock.unlock(passphrase: "fake swift setup passphrase 10", account: account) else {
            Issue.record("the new account did not unlock")
            return
        }
        #expect(StoredKeyCheck.select(from: account.metadata).source == .vault)
        #expect(StoredKeyCheck.select(from: account.metadata).verifies(unlocked.keys, userId: userId))
        #expect(StoredKeyCheck.select(from: account.metadata).verifies(keys, userId: userId))

        // A second recovery key needs the caller to say "replace".
        await #expect(throws: VaultProcedureError.recoveryKeyExists) {
            try await RecoveryKit.prepare(keys: keys, userId: userId, reader: store)
        }
        let kit = try await RecoveryKit.prepare(keys: keys, userId: userId, replacingExisting: true, reader: store)
        try await kit.commit(store: store)
        let after = try await store.readAccount()
        guard case .wrongKey = try await RecoveryUnlock.unlock(recoveryKeyText: recoveryKeyText, cached: after, reader: store) else {
            Issue.record("the replaced recovery key still opened the vault")
            return
        }
        guard case .opened = try await RecoveryUnlock.unlock(recoveryKeyText: kit.recoveryKeyText, cached: after, reader: store) else {
            Issue.record("the new recovery key did not open the vault")
            return
        }
    }
}
