import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-1: unlocking with a recovery key and saving a new passphrase, through the real
// AppSession, the real Supabase store and the recording client. The account is the one
// the web's own recovery reset started from (`recovery-reset` in web-vectors.json).

private let reset = VectorProcedures.named("recovery-reset")
private let recoveryKey = reset.recoveryKeyText!
private let newPassphrase = "Fake ios passphrase 05"

private let signInAndRecover = [
    "POST /auth/v1/token?grant_type=password",
    "GET vault", // the setup check
    "GET vault", // the recovery unlock reads the account
    "GET vault", // and the server's current vault
]

/// The re-wrap: a read before Argon2id, a read after it, the write, the read-back.
private let rewrap = ["GET vault", "GET vault", "PATCH vault", "GET vault"]

@MainActor
@Suite("Recovery-key unlock and the new passphrase")
struct RecoveryUnlockWriteTests {
    @Test func theRecoveryKeyOpensButNoKeyIsHeldUntilTheNewPassphraseIsSaved() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(VectorProcedures.recoveryAccount, recorder: recorder)
        #expect(session.hasRecoveryKey)
        session.useRecoveryKey()
        #expect(session.unlockMethod == .recoveryKey)

        await session.unlock(recoveryKey: recoveryKey)
        #expect(session.screen == .newPassphrase)
        // The keys are in PendingRecovery only. Nothing could decrypt a note.
        #expect(session.keyHolder.isEmpty)
        #expect(session.pendingRecovery != nil)
        #expect(recorder.writes.isEmpty)

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys.map(hex) == reset.masterKeyHex)
        #expect(session.pendingRecovery == nil)

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.requests.map(\.description) == signInAndRecover + rewrap)
        // One write: the vault and the retired legacy key check, whose version is the same.
        #expect(recorder.changedFields(from: VectorProcedures.recoveryAccount.metadata) == [[
            "encryption_key_check", "encryption_key_check_iv", "vault",
        ]])

        let before = VectorProcedures.recoveryAccount.metadata
        let after = recorder.account(reset.userId)
        // The new passphrase opens the vault; the old one opens nothing; the recovery
        // key still opens it.
        #expect(unlockPath(newPassphrase, after) == .vault)
        #expect(unlockPath(reset.oldPassphrase!, after) == nil)
        #expect(await recoveryKeyOpens(recoveryKey, after))
        #expect(!(await recoveryKeyOpens(reset.replacedRecoveryKeyText!, after)))
        // The recovery wrap and every unknown field are untouched, inside and outside
        // the vault.
        let beforeVault = try #require(before["vault"]?.objectValue)
        let afterVault = try #require(after.metadata["vault"]?.objectValue)
        #expect(sameBytes(afterVault["recoveryWrap"]?.objectValue, beforeVault["recoveryWrap"]?.objectValue))
        #expect(SupabaseMetadataStore.storedEqual(afterVault["futureField"], beforeVault["futureField"]))
        #expect(SupabaseMetadataStore.storedEqual(after.metadata["some_future_field"], before["some_future_field"]))
        #expect(SupabaseMetadataStore.storedEqual(after.metadata["encryption_salt"], before["encryption_salt"]))
        guard case .valid(let vault) = VaultMetadata.read(after.metadata["vault"]) else {
            Issue.record("no valid vault after the re-wrap")
            return
        }
        #expect(vault.wrapVersion == 2)
        #expect(vault.keyCheckVersion == 2)
    }

    @Test(arguments: [
        ("not a recovery key", RecoveryCopy.invalidKey),
        ("O5BM-ZXZ2-GRIW", RecoveryCopy.invalidKey),
        // A well-formed key, the one this account replaced.
        (reset.replacedRecoveryKeyText!, RecoveryCopy.wrongKey),
    ])
    func aWrongOrMalformedRecoveryKeyWritesNothingAndHoldsNothing(text: String, message: String) async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(VectorProcedures.recoveryAccount, recorder: recorder)
        session.useRecoveryKey()
        await session.unlock(recoveryKey: text)

        #expect(session.screen == .locked)
        #expect(session.unlockNoticeText == message)
        #expect(session.keyHolder.isEmpty)
        #expect(session.pendingRecovery == nil)
        #expect(recorder.writes.isEmpty)
        // A malformed key is refused before any read.
        if message == RecoveryCopy.invalidKey {
            #expect(recorder.requests.count == 2)
        }
    }

    @Test func anAccountWithNoRecoveryKeySaysSo() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(VectorAccounts.named("migrated"), recorder: recorder)
        #expect(!session.hasRecoveryKey)
        session.useRecoveryKey()
        await session.unlock(recoveryKey: recoveryKey)
        #expect(session.unlockNoticeText == RecoveryCopy.noRecoveryKey)
        #expect(session.keyHolder.isEmpty)
        #expect(recorder.writes.isEmpty)
    }

    @Test(arguments: [
        ("too short 1", PassphrasePolicy.Violation.tooShort.message),
        ("alllowercaseletters", PassphrasePolicy.Violation.tooFewCharacterClasses.message),
    ])
    func aPassphraseThatFailsThePolicyWritesNothing(passphrase: String, message: String) async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        let requestsBefore = recorder.requests.count

        await session.saveNewPassphrase(passphrase, confirmation: passphrase)
        #expect(session.newPassphraseError == message)
        #expect(session.screen == .newPassphrase)
        #expect(session.keyHolder.isEmpty)
        #expect(recorder.requests.count == requestsBefore)
    }

    @Test func passphrasesThatDoNotMatchWriteNothing() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        let requestsBefore = recorder.requests.count
        // The same text in composed and decomposed form does not match, as on the web.
        await session.saveNewPassphrase("Fake caf\u{E9} passphrase 6", confirmation: "Fake cafe\u{301} passphrase 6")
        #expect(session.newPassphraseError == RecoveryCopy.mismatch)
        #expect(session.keyHolder.isEmpty)
        #expect(recorder.requests.count == requestsBefore)
    }

    enum Exit: String, CaseIterable, Sendable {
        case cancel, lock, autoLock, signOut
    }

    @Test(arguments: Exit.allCases)
    func leavingTheNewPassphraseScreenWipesThePendingKeysAndWritesNothing(_ exit: Exit) async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let clock = WriteTestClock()
        recorder.server.add(VectorProcedures.recoveryAccount)
        let session = AppSession(gateway: recorder.gateway(), now: clock.now)
        await session.start()
        await session.signIn(email: VectorProcedures.recoveryAccount.email, password: VectorAccounts.password)
        session.useRecoveryKey()
        await session.unlock(recoveryKey: recoveryKey)
        let pending = try #require(session.pendingRecovery)

        switch exit {
        case .cancel:
            session.cancelRecovery()
            #expect(session.screen == .locked)
            #expect(session.unlockMethod == .passphrase)
        case .lock:
            session.lock()
            #expect(session.screen == .locked)
        case .autoLock:
            session.didEnterBackground()
            clock.advance(by: AppSession.defaultAutoLockAfter)
            session.didBecomeActive()
            #expect(session.screen == .locked)
        case .signOut:
            await session.signOut()
            #expect(session.screen == .signIn)
        }
        #expect(session.pendingRecovery == nil)
        #expect(session.keyHolder.isEmpty)
        // The discard runs on the recovery's actor; wait for it, then look.
        await Task.yield()
        await pending.discard()
        #expect(await pending.master.isWiped)
        let unusedStore = recorder.gateway().metadataStore(for: LowercaseUUID(reset.userId)!, mayWrite: { true })!
        await #expect(throws: VaultProcedureError.discarded) {
            _ = try await pending.setPassphrase(newPassphrase, store: unusedStore)
        }
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.records(userId: reset.userId), VectorProcedures.recoveryAccount.metadata))
    }

    @Test(arguments: Exit.allCases.filter { $0 != .cancel })
    func anExitWhileTheSaveRunsWritesNothing(_ exit: Exit) async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let clock = WriteTestClock()
        recorder.server.add(VectorProcedures.recoveryAccount)
        let session = AppSession(gateway: recorder.gateway(), now: clock.now)
        await session.start()
        await session.signIn(email: VectorProcedures.recoveryAccount.email, password: VectorAccounts.password)
        session.useRecoveryKey()
        await session.unlock(recoveryKey: recoveryKey)

        // Hold the last read before the write (the second read of the save).
        let held = HeldReply()
        recorder.server.holdAccountRead(afterSkipping: 1, held)
        let save = Task { await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase) }
        await held.untilArrived()
        switch exit {
        case .lock, .cancel:
            session.lock()
        case .autoLock:
            session.didEnterBackground()
            clock.advance(by: AppSession.defaultAutoLockAfter)
            session.didBecomeActive()
        case .signOut:
            await session.signOut()
        }
        held.open()
        await save.value

        #expect(recorder.writes.isEmpty)
        #expect(session.keyHolder.isEmpty)
        #expect(session.screen != .unlocked)
        #expect(sameBytes(recorder.server.records(userId: reset.userId), VectorProcedures.recoveryAccount.metadata))
    }

    @Test func aServerErrorOnTheWriteChangesNothingAndARetryAppliesOnce() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        recorder.server.scriptWrites(.refuse(.json(status: 503, ["code": .string("unexpected_failure"), "message": .string("fake")])))

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.mayNotHaveSaved)
        #expect(session.screen == .newPassphrase)
        #expect(session.keyHolder.isEmpty)
        #expect(sameBytes(recorder.server.records(userId: reset.userId), VectorProcedures.recoveryAccount.metadata))

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        #expect(recorder.writes.count == 2)
        let after = recorder.account(reset.userId)
        guard case .valid(let vault) = VaultMetadata.read(after.metadata["vault"]) else {
            Issue.record("no valid vault")
            return
        }
        // Applied once: one step up, not two.
        #expect(vault.wrapVersion == 2)
        #expect(unlockPath(newPassphrase, after) == .vault)
    }

    @Test func aLostAnswerThenARetryDoesNotWrapTwice() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.mayNotHaveSaved)
        #expect(session.keyHolder.isEmpty)
        let landed = recorder.account(reset.userId)
        #expect(unlockPath(newPassphrase, landed) == .vault)

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys.map(hex) == reset.masterKeyHex)
        // The retry found its own wrap and wrote nothing more.
        #expect(recorder.writes.count == 1)
        #expect(sameBytes(recorder.server.records(userId: reset.userId), landed.metadata))
    }

    /// The write lands, then the procedure's read-back fails.
    @Test func aReadBackThatFailsAfterTheWriteLandedNeverSaysNothingChanged() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        recorder.server.failAccountRead(afterSkipping: 2, with: URLError(.networkConnectionLost))

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(recorder.writes.count == 1)
        #expect(session.newPassphraseError == RecoveryCopy.mayNotHaveSaved)
        #expect(session.keyHolder.isEmpty)
        #expect(unlockPath(newPassphrase, recorder.account(reset.userId)) == .vault)

        // A retry finds its own wrap, writes nothing more, and unlocks.
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        #expect(recorder.writes.count == 1)
    }

    /// #428: the first try's write went out and its confirmation was lost, so the new
    /// passphrase may already be the one that works. A second try that fails offline,
    /// before it writes anything, must not say that nothing changed.
    @Test func anOfflineRetryAfterAWriteWentOutNeverSaysNothingChanged() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.mayNotHaveSaved)
        #expect(unlockPath(newPassphrase, recorder.account(reset.userId)) == .vault)

        for _ in 0..<2 {
            recorder.server.scriptAccountReads(.failure(URLError(.notConnectedToInternet)))
            await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
            #expect(session.newPassphraseError == RecoveryCopy.mayNotHaveSaved)
        }
        #expect(recorder.writes.count == 1)

        // Back online, a retry finds its own wrap and unlocks.
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)
        #expect(recorder.writes.count == 1)
    }

    /// The memory of a write ends with its recovery. After Cancel, a new recovery that
    /// fails offline before its first write did change nothing.
    @Test func aNewRecoveryForgetsTheWriteOfTheLastOne() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        recorder.server.scriptWrites(.refuse(.json(status: 503, ["code": .string("unexpected_failure"), "message": .string("fake")])))
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.mayNotHaveSaved)
        session.cancelRecovery()

        session.useRecoveryKey()
        await session.unlock(recoveryKey: recoveryKey)
        #expect(session.screen == .newPassphrase)
        let writes = recorder.writes.count
        recorder.server.scriptAccountReads(.failure(URLError(.notConnectedToInternet)))
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.offline)
        #expect(recorder.writes.count == writes)
    }

    @Test func noConnectionBeforeTheWriteSaysNothingChanged() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        recorder.server.scriptAccountReads(.failure(URLError(.notConnectedToInternet)))

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.offline)
        #expect(recorder.writes.isEmpty)
        #expect(session.keyHolder.isEmpty)
    }

    @Test func anotherDeviceChangedThePassphraseSoNothingIsWritten() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        let otherWrap = try #require(VectorProcedures.named("recovery-reset").writes.first?["vault"]?.objectValue?["wrappedKey"])
        // Another device re-wraps between the save's two reads.
        recorder.server.changeRecords(afterSkippingReads: 1, userId: reset.userId) { metadata in
            guard case .object(var vault)? = metadata["vault"] else { return }
            vault["wrappedKey"] = otherWrap
            metadata["vault"] = .object(vault)
        }
        let changed: [String: JSONValue] = {
            var metadata = VectorProcedures.recoveryAccount.metadata
            guard case .object(var vault)? = metadata["vault"] else { return metadata }
            vault["wrappedKey"] = otherWrap
            metadata["vault"] = .object(vault)
            return metadata
        }()

        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.changedElsewhere)
        #expect(session.keyHolder.isEmpty)
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.records(userId: reset.userId), changed))
    }

    /// Between this device's last read and its write, another one saves a new passphrase or a
    /// new recovery key. Neither is ever written over, and the reader is told.
    @Test(arguments: ["a new passphrase", "a new recovery key"])
    func aChangeThatLandsRightBeforeTheWriteStaysAndTheReaderIsTold(change: String) async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.inRecovery(recorder: recorder)
        let others = VectorProcedures.named("recovery-reset").writes[0]["vault"]!.objectValue!
        recorder.server.changeRecordsBeforeNextWrite(userId: reset.userId) { records in
            var vault = records["vault"]!.objectValue!
            if change == "a new passphrase" {
                for field in ["wrappedKey", "wrapIv", "kekSalt", "wrapVersion", "keyCheckVersion"] { vault[field] = others[field] }
            } else {
                var wrap = vault["recoveryWrap"]!.objectValue!
                wrap["recoveryVersion"] = .integer(9)
                vault["recoveryWrap"] = .object(wrap)
            }
            records["vault"] = .object(vault)
        }
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.newPassphraseError == RecoveryCopy.changedElsewhere)
        #expect(session.keyHolder.isEmpty)
        #expect(recorder.writes.count == 1)
        #expect(recorder.server.revision(userId: reset.userId) == 2)
        let after = recorder.account(reset.userId)
        #expect(unlockPath(newPassphrase, after) == nil)
        guard case .valid(let vault) = VaultMetadata.read(after.metadata["vault"]) else {
            Issue.record("no valid vault")
            return
        }
        #expect(change == "a new passphrase" ? vault.keyCheckVersion == 2 : vault.recoveryWrap?.recoveryVersion == 9)
        // Another try writes over neither: it stops at the passphrase, and carries the new
        // recovery key along.
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == (change == "a new passphrase" ? .newPassphrase : .unlocked))
        if change == "a new recovery key" {
            let wrap = recorder.account(reset.userId).metadata["vault"]?.objectValue?["recoveryWrap"]?.objectValue
            #expect(wrap?["recoveryVersion"] == .integer(9))
        }
    }

    @Test func theRecoveryKeyAndTheNewPassphraseNeverLeaveTheDeviceOrReachTheScreenText() async throws {
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(VectorProcedures.recoveryAccount, recorder: recorder)
        session.useRecoveryKey()
        await session.unlock(recoveryKey: reset.replacedRecoveryKeyText!)
        let wrongKeyNotice = session.unlockNoticeText
        await session.unlock(recoveryKey: recoveryKey)
        await session.saveNewPassphrase("too short 1", confirmation: "too short 1")
        let policyError = session.newPassphraseError
        await session.saveNewPassphrase(newPassphrase, confirmation: newPassphrase)
        #expect(session.screen == .unlocked)

        let secrets = [recoveryKey, reset.replacedRecoveryKeyText!, newPassphrase, "too short 1"]
        let compact = secrets.map { $0.replacingOccurrences(of: "-", with: "") }
        for request in recorder.requests {
            for secret in secrets + compact {
                #expect(!request.description.contains(secret))
                #expect(!request.bodyText.contains(secret))
                #expect(!request.headers.values.contains { $0.contains(secret) })
            }
        }
        for text in [wrongKeyNotice, policyError, session.unlockNoticeText, session.newPassphraseError].compactMap({ $0 }) {
            for secret in secrets + compact {
                #expect(!text.contains(secret))
            }
        }
    }
}
