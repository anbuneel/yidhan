import Foundation
import Testing
@testable import YidhanCore

// The sign-out confirmation: the reader's own Sign out asks first when this phone holds
// work the server does not. The owner is `RecordingSync`; the real count is in
// `UnsentWorkTests` (YidhanStoreTests). The cases where it must not ask, or must not
// delete, come first.

@MainActor
@Suite("Sign-out confirmation: where it should not fire", .serialized)
struct SignOutConfirmationShouldNotFireTests {
    private func unlocked() async -> (SessionHarness, RecordingSync, LowercaseUUID) {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        return (harness, sync, harness.session.user!.id)
    }

    @Test func nothingUnsentSignsOutAsBeforeWithNoQuestion() async {
        let (harness, sync, user) = await unlocked()
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation == nil)
        #expect(sync.calls.contains(.unsentAsked(user)))
        #expect(harness.session.screen == .signIn)
        #expect(sync.clears == 1)
        #expect(harness.gateway.signOutCount == 1)
    }

    @Test func cancelChangesNothing() async {
        let (harness, sync, user) = await unlocked()
        sync.unsent[user] = .notes(2)
        let keys = harness.session.keyHolder.keys
        let callsBefore = sync.calls.count
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation == .notes(2))
        harness.session.cancelSignOut()
        #expect(harness.session.signOutConfirmation == nil)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys === keys)
        #expect(harness.session.user?.id == user)
        #expect(sync.clears == 0)
        #expect(Array(sync.calls.dropFirst(callsBefore)) == [.unsentAsked(user)], "only the count was asked")
        #expect(harness.gateway.signOutCount == 0)
    }

    /// While the question shows, nothing has happened yet either.
    @Test func askingChangesNothing() async {
        let (harness, sync, user) = await unlocked()
        sync.unsent[user] = .unknown
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation == .unknown)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys != nil)
        #expect(sync.clears == 0)
        #expect(harness.gateway.signOutCount == 0)
    }

    /// A second tap asks again; it never deletes on its own.
    @Test func aSecondTapAsksAgainAndDeletesNothing() async {
        let (harness, sync, user) = await unlocked()
        sync.unsent[user] = .notes(1)
        await harness.session.requestSignOut()
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation == .notes(1))
        #expect(harness.session.screen == .unlocked)
        #expect(sync.clears == 0)
        #expect(harness.gateway.signOutCount == 0)
    }

    /// A confirm with no question on screen does nothing.
    @Test func aConfirmWithoutAQuestionDoesNothing() async {
        let (harness, sync, _) = await unlocked()
        await harness.session.confirmSignOut()
        #expect(harness.session.screen == .unlocked)
        #expect(sync.clears == 0)
        #expect(harness.gateway.signOutCount == 0)
    }

    /// A refused session while the question shows: back to sign-in, data kept, as today.
    /// The question goes with it, and a late "Sign out anyway" deletes nothing.
    @Test func aRefusedSessionDropsTheQuestionAndKeepsTheData() async {
        let (harness, sync, user) = await unlocked()
        sync.unsent[user] = .notes(3)
        await harness.session.requestSignOut()
        harness.session.sessionWasRefused()
        #expect(harness.session.signOutConfirmation == nil)
        #expect(harness.session.screen == .signIn)
        await harness.session.confirmSignOut()
        #expect(sync.clears == 0)
        #expect(harness.gateway.signOutCount == 0)
    }

    /// A refused session never asks: it is not the reader's sign-out.
    @Test func aRefusedSessionAsksNothing() async {
        let (harness, sync, user) = await unlocked()
        sync.unsent[user] = .notes(3)
        harness.session.sessionWasRefused()
        #expect(harness.session.signOutConfirmation == nil)
        #expect(!sync.calls.contains(.unsentAsked(user)))
        #expect(sync.clears == 0)
    }

    /// Lock and auto-lock are untouched: they ask nothing and delete nothing. A lock
    /// while the question shows drops it; a late confirm deletes nothing.
    @Test func lockAndAutoLockAskNothingAndDropTheQuestion() async {
        let (harness, sync, user) = await unlocked()
        sync.unsent[user] = .notes(1)
        harness.session.lock()
        #expect(harness.session.screen == .locked)
        #expect(!sync.calls.contains(.unsentAsked(user)))

        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation != nil)
        harness.session.sceneDidChange(to: .background)
        harness.clock.advance(by: AppSession.defaultAutoLockAfter)
        harness.session.sceneDidChange(to: .active)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.signOutConfirmation == nil)
        await harness.session.confirmSignOut()
        #expect(harness.session.screen == .locked)
        #expect(sync.clears == 0)
        #expect(harness.gateway.signOutCount == 0)
    }

    /// Account deletion signs out through `signOut`, which asks nothing, as before.
    @Test func theDirectSignOutAsksNothing() async {
        let (harness, sync, user) = await unlocked()
        sync.unsent[user] = .notes(1)
        await harness.session.signOut()
        #expect(harness.session.signOutConfirmation == nil)
        #expect(!sync.calls.contains(.unsentAsked(user)))
        #expect(sync.clears == 1)
    }

    /// Open note screens are saved only from the library, and before the count.
    @Test func openNotesAreSavedOnlyWhenUnlocked() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        var saves = 0
        harness.session.saveOpenNotes = { saves += 1 }
        await harness.signIn("migrated")
        #expect(harness.session.screen == .locked)
        await harness.session.requestSignOut()
        #expect(saves == 0)
    }
}

@MainActor
@Suite("Sign-out confirmation", .serialized)
struct SignOutConfirmationTests {
    @Test func unsentNotesAskThenSignOutAnywayDeletes() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        let user = harness.session.user!.id
        sync.unsent[user] = .notes(2)
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation == .notes(2))
        await harness.session.confirmSignOut()
        #expect(harness.session.signOutConfirmation == nil)
        #expect(harness.session.screen == .signIn)
        #expect(sync.clears == 1)
        #expect(harness.gateway.signOutCount == 1)
    }

    /// Signed in but locked: the count needs no key, so it asks there too.
    @Test func theUnlockScreenAsksToo() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signIn("migrated")
        #expect(harness.session.screen == .locked)
        let user = harness.session.user!.id
        sync.unsent[user] = .unknown
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation == .unknown)
        #expect(harness.session.screen == .locked)
        #expect(sync.clears == 0)
    }

    /// Words still on an open note screen are saved before the count, so it sees them.
    @Test func openNotesAreSavedBeforeTheCount() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let sync = RecordingSync()
        harness.session.attachSync(sync)
        await harness.signInAndUnlock("migrated")
        let user = harness.session.user!.id
        harness.session.saveOpenNotes = { sync.unsent[user] = .notes(1) }
        await harness.session.requestSignOut()
        #expect(harness.session.signOutConfirmation == .notes(1))
        #expect(sync.clears == 0)
    }

    @Test func theCopySaysHowManyOrThatItCannotTell() {
        #expect(SignOutCopy.message(for: .notes(1)).hasPrefix("1 note has changes"))
        #expect(SignOutCopy.message(for: .notes(3)).hasPrefix("3 notes have changes"))
        #expect(SignOutCopy.message(for: .unknown).hasPrefix("This phone may hold changes"))
        let unknownHasDigits = SignOutCopy.message(for: .unknown).contains { $0.isNumber }
        #expect(!unknownHasDigits)
        #expect(SignOutCopy.message(for: .otherChanges).contains("tag changes"))
        for work in [UnsentWork.notes(1), .notes(2), .otherChanges, .unknown] {
            #expect(SignOutCopy.message(for: work).contains("cannot be recovered"))
            #expect(work.needsConfirmation)
        }
        #expect(!UnsentWork.nothing.needsConfirmation)
    }
}
