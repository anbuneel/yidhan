import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// Where 169-1 meets 166-2: the follow-up writes and the recovery flow, running beside the
// library pull in the same session. Both run under one epoch. Neither may drop, double or
// outlive the other. The recorder allows the one metadata write and the pull's reads.

/// One store write: the fresh read, the write, the read-back.
private let storeWrite = ["GET /auth/v1/user", "PUT /auth/v1/user", "GET /auth/v1/user"]

/// The migration: a read after Argon2id, the store write, the procedure's read-back.
private let migration = ["GET /auth/v1/user"] + storeWrite + ["GET /auth/v1/user"]

private let signInAndUnlock = [
    "POST /auth/v1/token?grant_type=password",
    "GET /auth/v1/user",
    "GET /auth/v1/user",
]

@MainActor
@Suite("Follow-ups and recovery beside the library pull")
struct FollowUpLibraryTests {
    @Test func aLockDuringAFollowUpWhileAPullIsInFlightKeepsNothingAndWritesNothing() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        PulledFixtures.seed(recorder.server, account: account, count: 2)
        let session = await WriteSession.signedIn(account, recorder: recorder)

        // Hold the store's fresh read, just before the write, and the pull's first read.
        let heldWriteRead = HeldReply()
        recorder.server.holdUserRead(afterSkipping: 2, heldWriteRead)
        let heldPull = HeldReply()
        recorder.server.holdRestRead(table: "notes", offset: 0, heldPull)

        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        let tickets = try #require(session.followUp)
        let pull = Task { await session.loadLibrary() }
        await heldWriteRead.untilArrived()
        await heldPull.untilArrived()
        #expect(session.library.state == .loading)

        session.lock()
        // The lock itself wipes everything, while both requests are still held.
        #expect(session.keyHolder.isEmpty)
        #expect(session.library.state == .idle)
        #expect(session.followUp == nil)
        #expect(tickets.migration?.master.isWiped == true)

        heldPull.open()
        heldWriteRead.open()
        await pull.value
        await session.followUpsFinished()

        #expect(session.screen == .locked)
        #expect(session.library.state == .idle)
        #expect(session.keyHolder.isEmpty)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.metadata(userId: account.userId), account.metadata))
    }

    @Test func cancellingARecoveryLeavesNoLibraryAndNoKeys() async throws {
        let reset = VectorProcedures.named("recovery-reset")
        let recorder = Recorder(policy: MetadataWritePolicy())
        recorder.server.setRows(sealedNotes(userId: reset.userId, masterKeyHex: reset.masterKeyHex, count: 2), table: "notes", userId: reset.userId)
        let session = await WriteSession.signedIn(VectorProcedures.recoveryAccount, recorder: recorder)

        // Unlocked with the passphrase, the library loaded.
        await session.unlock(passphrase: try #require(reset.oldPassphrase))
        #expect(session.screen == .unlocked)
        await session.followUpsFinished()
        await session.loadLibrary()
        #expect(session.library.notes.count == 2)

        // A refresh is in flight when the reader locks and turns to the recovery key.
        let heldPull = HeldReply()
        recorder.server.holdRestRead(table: "notes", offset: 0, heldPull)
        let pull = Task { await session.loadLibrary() }
        await heldPull.untilArrived()
        session.lock()
        session.useRecoveryKey()
        await session.unlock(recoveryKey: try #require(reset.recoveryKeyText))
        #expect(session.screen == .newPassphrase)
        let pending = try #require(session.pendingRecovery)
        #expect(session.keyHolder.isEmpty)
        #expect(session.library.state == .idle)

        // No pull starts while the keys are pending.
        let before = recorder.requests.count
        await session.loadLibrary()
        #expect(recorder.requests.count == before)
        #expect(session.library.state == .idle)

        // The old refresh returns now, into the recovery flow: it keeps nothing.
        heldPull.open()
        await pull.value
        #expect(session.library.state == .idle)

        session.cancelRecovery()
        #expect(session.screen == .locked)
        #expect(session.pendingRecovery == nil)
        #expect(session.keyHolder.isEmpty)
        #expect(session.library.state == .idle)
        // The cancel itself discards the pending keys; the test does not.
        for _ in 0..<200 where !(await pending.master.isWiped) {
            await Task.yield()
        }
        #expect(await pending.master.isWiped)
        await session.loadLibrary()
        #expect(session.library.state == .idle)

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.metadata(userId: reset.userId), VectorProcedures.recoveryAccount.metadata))
    }

    @Test func aFollowUpWriteAndAPullInTheSameUnlockBothCompleteOnceEach() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        PulledFixtures.seed(recorder.server, account: account, count: 2)
        let session = await WriteSession.signedIn(account, recorder: recorder)

        // The migration waits just before its write while a whole pull runs.
        let heldWriteRead = HeldReply()
        recorder.server.holdUserRead(afterSkipping: 2, heldWriteRead)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        await heldWriteRead.untilArrived()
        await session.loadLibrary()
        #expect(session.library.notes.count == 2)

        heldWriteRead.open()
        await session.followUpsFinished()
        #expect(session.library.notes.count == 2)
        #expect(session.keyHolder.keys.map(hex) == account.masterKeyHex)

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.writes.count == 1)
        #expect(recorder.writtenData.map { $0.keys.sorted() } == [["vault"]])
        let after = recorder.account(account.userId)
        #expect(unlockPath(account.rightPassphrase, after) == .vault)
        // Each side sent its own requests, once, in its own order.
        let descriptions = recorder.requests.map(\.description)
        #expect(descriptions.filter { $0.contains("/auth/v1/") } == signInAndUnlock + migration)
        #expect(descriptions.filter { $0.hasPrefix("GET /rest/v1/") } == PulledFixtures.pull())

        // A second unlock and pull: the account is migrated, so no second write.
        session.lock()
        await session.unlock(passphrase: account.rightPassphrase)
        await session.loadLibrary()
        await session.followUpsFinished()
        #expect(session.library.notes.count == 2)
        #expect(recorder.writes.count == 1)
    }
}

@MainActor
@Suite("Auto-lock under the reader's setting")
struct AutoLockSettingWipeTests {
    /// 172-4 reads the auto-lock time from settings at each background. When it fires,
    /// it is a lock like any other: the pending recovery keys and the follow-up tickets go.
    @Test func anAutoLockAtTheChosenTimeWipesPendingRecoveryKeys() async throws {
        let reset = VectorProcedures.named("recovery-reset")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let clock = WriteTestClock()
        recorder.server.add(VectorProcedures.recoveryAccount)
        let session = AppSession(gateway: recorder.gateway(), now: clock.now)
        session.autoLockSetting = { _ in .seconds(60) }
        await session.start()
        await session.signIn(email: VectorProcedures.recoveryAccount.email, password: VectorAccounts.password)
        session.useRecoveryKey()
        await session.unlock(recoveryKey: try #require(reset.recoveryKeyText))
        let pending = try #require(session.pendingRecovery)

        // Shorter than the chosen time: nothing happens.
        session.didEnterBackground()
        clock.advance(by: .seconds(59))
        session.didBecomeActive()
        #expect(session.screen == .newPassphrase)
        #expect(session.pendingRecovery === pending)

        session.didEnterBackground()
        clock.advance(by: .seconds(60))
        session.didBecomeActive()
        #expect(session.screen == .locked)
        #expect(session.pendingRecovery == nil)
        #expect(session.keyHolder.isEmpty)
        for _ in 0..<200 where !(await pending.master.isWiped) {
            await Task.yield()
        }
        #expect(await pending.master.isWiped)
        #expect(recorder.writes.isEmpty)
    }

    @Test func anAutoLockAtTheChosenTimeWipesFollowUpTickets() async throws {
        let account = VectorAccounts.named("unmigrated")
        let recorder = Recorder(policy: MetadataWritePolicy())
        let clock = WriteTestClock()
        recorder.server.add(FakeSupabaseServer.Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: account.metadata))
        let session = AppSession(gateway: recorder.gateway(), now: clock.now)
        session.autoLockSetting = { _ in .seconds(60) }
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)

        let held = HeldReply()
        recorder.server.holdUserRead(afterSkipping: 2, held)
        await session.unlock(passphrase: account.rightPassphrase)
        let tickets = try #require(session.followUp)
        await held.untilArrived()
        session.didEnterBackground()
        clock.advance(by: .seconds(60))
        session.didBecomeActive()
        #expect(session.screen == .locked)
        #expect(session.followUp == nil)
        #expect(tickets.migration?.master.isWiped == true)
        held.open()
        await session.followUpsFinished()
        #expect(recorder.writes.isEmpty)
        #expect(sameBytes(recorder.server.metadata(userId: account.userId), account.metadata))
    }
}

/// `count` notes sealed with this key, for an account the library vectors do not cover.
private func sealedNotes(userId: String, masterKeyHex: String, count: Int) -> [JSONValue] {
    var bytes: [UInt8] = []
    var index = masterKeyHex.startIndex
    while index < masterKeyHex.endIndex {
        let next = masterKeyHex.index(index, offsetBy: 2)
        bytes.append(UInt8(masterKeyHex[index..<next], radix: 16)!)
        index = next
    }
    let keys = try! MasterKey(bytes: bytes)
    let owner = LowercaseUUID(userId)!
    return (1...count).map { n in
        let id = PulledFixtures.noteId(n)
        let note = try! ValidatedNote(title: "Fake note \(n)", content: "<p>Fake body \(n)</p>")
        let sealed = try! NoteCipher.encrypt(note, noteId: LowercaseUUID(id)!, userId: owner, keys: keys)
        return .object([
            "id": .string(id),
            "user_id": .string(owner.value),
            "title": .string(""),
            "content": .string(""),
            "encrypted_payload": .string(sealed.ciphertext),
            "encryption_iv": .string(sealed.iv),
            "encryption_version": .integer(sealed.version),
            "content_hash": .string(sealed.contentHash),
            "pinned": .bool(false),
            "deleted_at": .null,
            "created_at": .string("2026-12-01T09:00:00.123456+00:00"),
            "updated_at": .string("2026-12-0\(n)T09:00:00.123456+00:00"),
            "display_updated_at": .null,
        ])
    }
}
