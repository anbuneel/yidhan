import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-1: the follow-ups after a passphrase unlock, through the real AppSession, the real
// Supabase store and the recording client. The recorder allows exactly one kind of
// write, a change to the account's row (`MetadataWritePolicy`).

private let signInAndUnlock = [
    "POST /auth/v1/token?grant_type=password",
    "GET vault", // the setup check on reaching the unlock screen
    "GET vault", // the unlock's read
]

/// The migration: a read after Argon2id, the write, the procedure's read-back.
private let migration = ["GET vault", "PATCH vault", "GET vault"]

/// The key-check upgrade: the procedure's read, then the write.
private let keyCheckUpgrade = ["GET vault", "PATCH vault"]

/// Asking about the marker for older apps, after everything else. It is there already.
private let marker = ["GET /auth/v1/user"]

@MainActor
@Suite("Follow-ups: migration and key-check upgrade")
struct FollowUpWriteTests {
    @Test func anUnmigratedAccountIsMigratedOnceWithTheVaultAlone() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)

        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        await session.followUpsFinished()

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        let nonVersionRequests = recorder.requests.map(\.description).filter { $0 != "GET /rest/v1/schema_version?select=min_ios_version" }
        #expect(nonVersionRequests == signInAndUnlock + migration + marker)
        // The write changes the vault and nothing else.
        #expect(recorder.changedFields(from: account.metadata) == [["vault"]])

        let after = recorder.account(account.userId)
        guard case .valid(let vault) = VaultMetadata.read(after.metadata["vault"]) else {
            Issue.record("no valid vault after the migration")
            return
        }
        #expect(vault.wrapVersion == 1)
        #expect(vault.keyCheckVersion == 1)
        // Every other field is as it was, the unknown one included.
        var expected = account.metadata
        expected["vault"] = after.metadata["vault"]
        #expect(sameBytes(after.metadata, expected))
        // The vault opens with the passphrase, to the same K.
        #expect(unlockPath(account.rightPassphrase, after) == .vault)
        #expect(session.followUp?.migration?.master.isWiped == true)

        // A second unlock finds the vault and writes nothing.
        session.lock()
        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
        #expect(session.keyHolder.keys.map(hex) == account.masterKeyHex)
        #expect(recorder.writes.count == 1)
    }

    @Test func aV1KeyCheckIsUpgradedFirstThenTheAccountMigrates() async throws {
        let account = VectorAccounts.named("unmigrated-v1-key-check")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)

        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        let nonVersionRequests = recorder.requests.map(\.description).filter { $0 != "GET /rest/v1/schema_version?select=min_ios_version" }
        #expect(nonVersionRequests == signInAndUnlock + keyCheckUpgrade + migration + marker)
        // The web's order and fields: the three key-check fields, then the vault.
        let webUpgrade = try #require(account.attempts.first { $0.result == "unlocked" }?.writes.first)
        #expect(recorder.changedFields(from: account.metadata) == [webUpgrade.keys.sorted(), ["vault"]])

        let after = recorder.account(account.userId)
        #expect(after.metadata["encryption_key_check_version"] == .integer(2))
        #expect(KeyCheckFormat.ofLegacyKeyCheck(stored: after.metadata["encryption_key_check_version"]) == .current)
        #expect(unlockPath(account.rightPassphrase, after) == .vault)
        #expect(after.metadata["some_future_field"] == account.metadata["some_future_field"])
        // The upgraded legacy check opens with the same K, through the legacy path.
        var legacyOnly = after.metadata
        legacyOnly["vault"] = nil
        let legacy = AccountMetadata(userId: after.userId, metadata: legacyOnly)
        #expect(unlockPath(account.rightPassphrase, legacy) == .legacy)
    }

    @Test func anotherDeviceMigratedFirstSoNothingIsWritten() async throws {
        let account = VectorAccounts.named("unmigrated")
        let otherDevicesVault = try #require(VectorProcedures.named("migration").writes.first?["vault"])
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)
        // The vault lands between the unlock's read and the migration's own read.
        recorder.server.changeRecords(afterSkippingReads: 1, userId: account.userId) { $0["vault"] = otherDevicesVault }

        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()

        #expect(recorder.writes.isEmpty)
        var expected = account.metadata
        expected["vault"] = otherDevicesVault
        #expect(sameBytes(recorder.server.records(userId: account.userId), expected))
        #expect(session.followUp?.migration?.master.isWiped == true)
        #expect(session.screen == .unlocked)
    }

    @Test func theAccountChangedBetweenTheProcedureReadAndTheWriteSoTheStoreStops() async throws {
        let account = VectorAccounts.named("unmigrated")
        let otherDevicesVault = try #require(VectorProcedures.named("migration").writes.first?["vault"])
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)
        // The procedure's read after Argon2id sees no vault. The other device's lands before
        // the write does, so the write names an old revision and changes no row.
        recorder.server.changeRecordsBeforeNextWrite(userId: account.userId) { $0["vault"] = otherDevicesVault }

        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()

        #expect(recorder.writes.count == 1)
        var expected = account.metadata
        expected["vault"] = otherDevicesVault
        #expect(sameBytes(recorder.server.records(userId: account.userId), expected))
        #expect(session.followUp?.migration?.master.isWiped == true)
    }

    /// A passphrase changed on another device retires the legacy key check. The upgrade must
    /// not put a working one back: the old passphrase would open the notes again.
    @Test func theKeyCheckUpgradeNeverGoesOverAPassphraseChangedMeanwhile() async throws {
        let account = VectorAccounts.named("unmigrated-v1-key-check")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)
        var theirs = account.metadata
        theirs["encryption_key_check"] = .string("cmV0aXJlZCBvbiBhbm90aGVyIGRldmljZQ==")
        theirs["vault"] = try #require(VectorProcedures.named("migration").writes.first?["vault"])
        recorder.server.changeRecordsBeforeNextWrite(userId: account.userId) { [theirs] in $0 = theirs }

        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
        #expect(recorder.writes.count == 1)
        #expect(sameBytes(recorder.server.records(userId: account.userId), theirs))
    }

    enum Interruption: String, CaseIterable, Sendable {
        case lock, autoLock, signOut
    }

    /// The migration's own read is held; the user locks, auto-locks or signs out; then
    /// the read is answered.
    @Test(arguments: Interruption.allCases)
    func anInterruptionDuringTheMigrationReadWritesNothing(_ interruption: Interruption) async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let clock = WriteTestClock()
        recorder.server.add(FakeSupabaseServer.Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: account.metadata))
        let session = AppSession(gateway: recorder.gateway(), now: clock.now)
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)

        let held = HeldReply()
        recorder.server.holdAccountRead(afterSkipping: 1, held)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        let tickets = try #require(session.followUp)
        await held.untilArrived()
        #expect(tickets.migration?.master.isWiped == false)
        switch interruption {
        case .lock:
            session.lock()
        case .autoLock:
            session.didEnterBackground()
            clock.advance(by: AppSession.defaultAutoLockAfter)
            session.didBecomeActive()
        case .signOut:
            await session.signOut()
        }
        // Wiped by the interruption itself, while the read is still held.
        #expect(session.followUp == nil)
        #expect(tickets.migration?.master.isWiped == true)
        held.open()
        await session.followUpsFinished()

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.records(userId: account.userId), account.metadata))
        #expect(session.keyHolder.isEmpty)
    }

    @Test func switchingAccountsDuringTheMigrationCarriesNothingAcross() async throws {
        let first = VectorAccounts.named("unmigrated")
        // Another user id: every other vector account shares the first one's.
        let second = VectorAccounts.named("migrated-other-user")
        let recorder = Recorder(policy: MetadataWritePolicy())
        recorder.server.add(second)
        let session = await WriteSession.signedIn(first, recorder: recorder)

        let held = HeldReply()
        recorder.server.holdAccountRead(afterSkipping: 1, held)
        await session.unlock(passphrase: first.rightPassphrase)
        await held.untilArrived()
        await session.signOut()
        await session.signIn(email: second.email, password: VectorAccounts.password)
        held.open()
        await session.followUpsFinished()

        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.records(userId: first.userId), first.metadata))
        #expect(sameBytes(recorder.server.records(userId: second.userId), second.metadata))
    }

    @Test func aWriteThatChangesNoRowLeavesTheServerAsItWasAndTheUserUnlocked() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)
        recorder.server.scriptWrites(.matchNoRow)

        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()

        #expect(recorder.writes.count == 1)
        #expect(sameBytes(recorder.server.records(userId: account.userId), account.metadata))
        #expect(session.followUp?.migration?.master.isWiped == true)
        // The unlock stands; nothing is shown. The next unlock tries again.
        #expect(session.screen == .unlocked)
        #expect(session.unlockNoticeText == nil)
        #expect(session.keyHolder.keys.map(hex) == account.masterKeyHex)
    }

    @Test(arguments: ["server error", "lost answer"])
    func aFailedWriteIsTriedAgainOnTheNextUnlockAndAppliedOnce(_ failure: String) async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)
        if failure == "server error" {
            recorder.server.scriptWrites(.refuse(.json(status: 500, ["code": .string("unexpected_failure"), "message": .string("fake")])))
        } else {
            recorder.server.scriptWrites(.applyThenLose(URLError(.networkConnectionLost)))
        }

        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()
        #expect(session.screen == .unlocked)
        let afterFirst = recorder.server.records(userId: account.userId)
        if failure == "server error" {
            #expect(sameBytes(afterFirst, account.metadata))
        } else {
            #expect(afterFirst?["vault"] != nil)
        }

        session.lock()
        await session.unlock(passphrase: account.rightPassphrase)
        await session.followUpsFinished()

        // One write landed in all: the 500 was not applied, and a lost answer is found
        // by the next unlock as a vault already present.
        #expect(recorder.writes.count == (failure == "server error" ? 2 : 1))
        let after = recorder.account(account.userId)
        #expect(unlockPath(account.rightPassphrase, after) == .vault)
    }

    @Test func aSecondUnlockWhileTheFirstWriteIsInFlightDoesNotMigrateTwice() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let session = await WriteSession.signedIn(account, recorder: recorder)
        let held = HeldReply()
        recorder.server.holdNextWrite(held)

        await session.unlock(passphrase: account.rightPassphrase)
        await held.untilArrived()
        // The write has gone out. Lock and unlock again before it is answered.
        session.lock()
        await session.unlock(passphrase: account.rightPassphrase)
        held.open()
        await session.followUpsFinished()

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.writes.count == 1)
        #expect(unlockPath(account.rightPassphrase, recorder.account(account.userId)) == .vault)
    }

    @Test func aWrongPassphraseWritesNothingAndHoldsNoKeys() async throws {
        for name in ["unmigrated", "unmigrated-v1-key-check"] {
            let account = VectorAccounts.named(name)
            let recorder = Recorder(policy: MetadataWritePolicy())
            let session = await WriteSession.signedIn(account, recorder: recorder)
            await session.unlock(passphrase: account.wrongPassphrase)
            await session.followUpsFinished()
            #expect(session.keyHolder.isEmpty)
            #expect(session.followUp == nil)
            #expect(recorder.writes.isEmpty, "\(name)")
        }
    }
}
