import Foundation
import Testing
@testable import YidhanCore

// 169-1: every follow-up ticket a passphrase unlock returns is either run or wiped. The
// writing paths are tested against the recording client in YidhanSupabaseTests; these
// are the paths that must not write at all.

@MainActor
@Suite("Session: follow-up tickets are run or wiped")
struct FollowUpTicketTests {
    @Test func aGatewayThatCannotWriteWipesTheTicketsAndKeepsTheKeys() async throws {
        let harness = SessionHarness(accounts: ["unmigrated-v1-key-check"])
        await harness.signInAndUnlock("unmigrated-v1-key-check")
        #expect(harness.session.screen == .unlocked)
        await harness.session.followUpsFinished()

        let unlocked = try #require(harness.unlocks.all.last)
        let migration = try #require(unlocked.followUp.migration)
        let upgrade = try #require(unlocked.followUp.legacyKeyCheckUpgrade)
        #expect(migration.master.isWiped)
        #expect(upgrade.keys.isWiped)
        #expect(harness.session.keyHolder.keys?.isWiped == false)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func anUnlockDroppedByALockWipesItsTickets() async throws {
        let harness = SessionHarness(accounts: ["unmigrated-v1-key-check"])
        await harness.signIn("unmigrated-v1-key-check")
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let unlock = Task { await harness.session.unlock(passphrase: harness.account("unmigrated-v1-key-check").rightPassphrase) }
        await gate.untilArrived()
        harness.session.lock()
        await gate.open()
        await unlock.value

        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.followUp == nil)
        let unlocked = try #require(harness.unlocks.all.last)
        #expect(unlocked.keys.isWiped)
        #expect(unlocked.followUp.migration?.master.isWiped == true)
        #expect(unlocked.followUp.legacyKeyCheckUpgrade?.keys.isWiped == true)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func aMigratedAccountHasNoTicketsToRun() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        await harness.session.followUpsFinished()
        let unlocked = try #require(harness.unlocks.all.last)
        #expect(unlocked.followUp.migration == nil)
        #expect(unlocked.followUp.legacyKeyCheckUpgrade == nil)
        #expect(harness.session.followUp == nil)
    }

    @Test func theRecoveryFormIsOfferedOnlyOnTheUnlockScreen() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.session.useRecoveryKey()
        #expect(harness.session.unlockMethod == .passphrase)
        await harness.signIn("migrated")
        harness.session.useRecoveryKey()
        #expect(harness.session.unlockMethod == .recoveryKey)
        harness.session.usePassphrase()
        #expect(harness.session.unlockMethod == .passphrase)
        // A save off the new-passphrase screen does nothing.
        await harness.session.saveNewPassphrase("Fake passphrase 07 ok", confirmation: "Fake passphrase 07 ok")
        #expect(harness.session.screen == .locked)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func newPassphraseErrorsUseTheWebsCopy() {
        #expect(AppSession.newPassphraseText(for: PassphrasePolicy.Violation.tooShort) == PassphrasePolicy.Violation.tooShort.message)
        #expect(AppSession.newPassphraseText(for: AuthGatewayError.network) == RecoveryCopy.offline)
        #expect(AppSession.newPassphraseText(for: VaultProcedureError.changedElsewhere) == RecoveryCopy.changedElsewhere)
        #expect(AppSession.newPassphraseText(for: VaultProcedureError.accountChanged) == RecoveryCopy.changedElsewhere)
        #expect(AppSession.newPassphraseText(for: VaultProcedureError.notPersisted) == RecoveryCopy.mayNotHaveSaved)
        #expect(AppSession.newPassphraseText(for: AuthGatewayError.server(message: "secret detail")) == RecoveryCopy.mayNotHaveSaved)
        #expect(AppSession.newPassphraseText(for: KeyMemoryError.wiped) == RecoveryCopy.mayNotHaveSaved)
    }
}
