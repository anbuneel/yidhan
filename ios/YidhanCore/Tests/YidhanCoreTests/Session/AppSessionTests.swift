import Foundation
import Testing
@testable import YidhanCore

// Milestone 166: sign-in, unlock, lock and auto-lock, with no writes. The cases where
// something should NOT happen come first.

@MainActor
@Suite("Session: where it should not fire")
struct SessionShouldNotFireTests {
    @Test func manualLockLeavesNoKeyInTheHolder() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys != nil)

        harness.session.lock()

        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.keyHolder.userId == nil)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.user != nil, "lock keeps the user signed in")
    }

    @Test func signOutLeavesNoKeyInTheHolder() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        #expect(harness.session.keyHolder.keys != nil)

        await harness.session.signOut()

        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.keyHolder.userId == nil)
        #expect(harness.session.user == nil)
        #expect(harness.session.screen == .signIn)
        #expect(harness.gateway.signOutCount == 1)
    }

    @Test func backgroundedPastTheAutoLockTimeShowsTheUnlockScreen() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")

        harness.session.didEnterBackground()
        harness.clock.advance(by: AppSession.defaultAutoLockAfter)
        harness.session.didBecomeActive()

        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func backgroundedJustUnderTheAutoLockTimeStaysUnlocked() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")

        harness.session.didEnterBackground()
        harness.clock.advance(by: AppSession.defaultAutoLockAfter - .seconds(1))
        harness.session.didBecomeActive()

        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys != nil)
    }

    @Test func theAutoLockTimeIsTheWebDefaultOfOneHour() {
        #expect(AppSession.defaultAutoLockAfter == .seconds(3600))
    }

    @Test func timeInFrontDoesNotCountTowardAutoLock() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")

        // Two short trips to the background, with a long stretch in front between them.
        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(30 * 60))
        harness.session.didBecomeActive()
        harness.clock.advance(by: .seconds(4 * 60 * 60))
        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(30 * 60) - .seconds(1))
        harness.session.didBecomeActive()

        #expect(harness.session.screen == .unlocked)
    }

    @Test func becomingActiveWithoutABackgroundTripDoesNotLock() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        harness.clock.advance(by: .seconds(10 * 60 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .unlocked)
    }

    @Test func autoLockDuringARunningUnlockHandsTheKeysToNobody() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let session = harness.session
        let passphrase = harness.account("migrated").rightPassphrase

        let unlocking = Task { await session.unlock(passphrase: passphrase) }
        await gate.untilArrived()
        session.didEnterBackground()
        harness.clock.advance(by: AppSession.defaultAutoLockAfter)
        session.didBecomeActive()
        await gate.open()
        await unlocking.value

        #expect(session.keyHolder.isEmpty)
        #expect(session.screen == .locked)
        #expect(!session.isWorking)
    }

    @Test(arguments: ["unmigrated", "unmigrated-v1-key-check", "unmigrated-v1-key-check-version-as-string"])
    func unmigratedAndOldKeyCheckAccountsUnlockWithZeroWrites(name: String) async {
        let harness = SessionHarness(accounts: [name])
        let account = harness.account(name)
        await harness.signInAndUnlock(name)

        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys.map(hex) == account.attempts.first { $0.result == "unlocked" }?.masterKeyHex)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func theWebUpgradesAV1KeyCheckOnUnlockAndThisDoesNot() async {
        // The vector records the web's write, so this test stops passing for the wrong
        // reason if the vector ever changes.
        let account = Fixtures.web.vault.account("unmigrated-v1-key-check")
        #expect(account.attempts.first { $0.result == "unlocked" }?.writes.count == 1)

        let harness = SessionHarness(accounts: ["unmigrated-v1-key-check"])
        await harness.signInAndUnlock("unmigrated-v1-key-check")
        #expect(harness.session.screen == .unlocked)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func signingOutDuringAnUnlockThenInAsAnotherUserShowsNothingOfTheFirst() async {
        let harness = SessionHarness(accounts: ["migrated", "migrated-other-user"])
        await harness.signIn("migrated")
        let firstUser = harness.session.user
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let session = harness.session
        let firstPassphrase = harness.account("migrated").rightPassphrase

        // The read takes the first user's account, then waits; the unlock that follows
        // would open the first user's vault.
        let unlocking = Task { await session.unlock(passphrase: firstPassphrase) }
        await gate.untilArrived()
        await session.signOut()
        harness.gateway.gateAfterRead = nil
        await session.signIn(email: harness.account("migrated-other-user").email, password: VaultVectors.Account.password)
        await gate.open()
        await unlocking.value

        #expect(session.keyHolder.isEmpty)
        #expect(session.keyHolder.userId == nil)
        #expect(session.screen == .locked)
        #expect(session.user == SignedInUser(id: uuid(harness.account("migrated-other-user").userId)))
        #expect(session.user != firstUser)
        #expect(session.unlockNotice == nil)
        #expect(!session.isWorking)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func aReaderThatAnswersForAnotherUserIsRefused() async throws {
        let first = Fixtures.web.vault.account("migrated")
        let other = Fixtures.web.vault.account("migrated-other-user")
        let reader = ExpectedUserReader(base: ReadOnlyView(store: other.store), userId: uuid(first.userId))
        await #expect(throws: VaultProcedureError.accountChanged) {
            _ = try await PassphraseUnlock.unlock(passphrase: first.rightPassphrase, reader: reader)
        }
    }

    @Test func aReadThatReturnsAnotherUserNeverUnlocks() async {
        // The read waits until after the switch, so it returns the second user's
        // account. The first user's passphrase must not be tried against it.
        let harness = SessionHarness(accounts: ["migrated", "migrated-other-user"])
        await harness.signIn("migrated")
        let gate = Gate()
        harness.gateway.gateBeforeRead = gate
        let session = harness.session
        let passphrase = harness.account("migrated").rightPassphrase

        let unlocking = Task { await session.unlock(passphrase: passphrase) }
        await gate.untilArrived()
        await session.signOut()
        harness.gateway.gateBeforeRead = nil
        await session.signIn(email: harness.account("migrated-other-user").email, password: VaultVectors.Account.password)
        await gate.open()
        await unlocking.value

        #expect(session.keyHolder.isEmpty)
        #expect(session.screen == .locked)
        #expect(session.user == SignedInUser(id: uuid(harness.account("migrated-other-user").userId)))
    }

    @Test func aWrongPassphraseUnlocksNothingAndFiveInARowBehaveTheSame() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let account = harness.account("migrated")
        await harness.signIn("migrated")
        let readsBefore = harness.gateway.readCount

        for attempt in 1...UnlockCopy.maxFailedAttempts {
            await harness.session.unlock(passphrase: account.wrongPassphrase)
            #expect(harness.session.screen == .locked)
            #expect(harness.session.keyHolder.isEmpty)
            #expect(harness.gateway.allWrites.isEmpty)
            if attempt < UnlockCopy.maxFailedAttempts {
                #expect(harness.session.unlockNoticeText == UnlockCopy.wrongPassphrase(attemptsRemaining: UnlockCopy.maxFailedAttempts - attempt))
            }
        }
        #expect(harness.session.unlockNoticeText == "Too many incorrect attempts. Try again in 60s.")
        #expect(harness.gateway.readCount == readsBefore + UnlockCopy.maxFailedAttempts)

        // During the lockout even the right passphrase is not tried, and nothing is read.
        await harness.session.unlock(passphrase: account.rightPassphrase)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.gateway.readCount == readsBefore + UnlockCopy.maxFailedAttempts)

        harness.clock.advance(by: .seconds(UnlockCopy.lockoutSeconds))
        #expect(harness.session.lockoutSecondsRemaining == nil)
        #expect(harness.session.unlockNoticeText == nil, "a lockout that ran out shows nothing")
        await harness.session.unlock(passphrase: account.rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func aLockoutBelongsToItsUser() async {
        let harness = SessionHarness(accounts: ["migrated", "migrated-other-user"])
        await harness.signIn("migrated")
        for _ in 1...UnlockCopy.maxFailedAttempts {
            await harness.session.unlock(passphrase: harness.account("migrated").wrongPassphrase)
        }
        #expect(harness.session.lockoutSecondsRemaining != nil)
        await harness.session.signOut()

        await harness.signIn("migrated-other-user")
        #expect(harness.session.lockoutSecondsRemaining == nil)
        let reads = harness.gateway.readCount
        await harness.session.unlock(passphrase: harness.account("migrated-other-user").wrongPassphrase)
        #expect(harness.gateway.readCount == reads + 1, "the other user's attempt is tried")
        #expect(harness.session.unlockNoticeText == UnlockCopy.wrongPassphrase(attemptsRemaining: 4))
    }

    @Test func aLockoutOutlastsSignOutForTheSameUser() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        for _ in 1...UnlockCopy.maxFailedAttempts {
            await harness.session.unlock(passphrase: harness.account("migrated").wrongPassphrase)
        }
        await harness.session.signOut()
        await harness.signIn("migrated")
        #expect(harness.session.lockoutSecondsRemaining != nil)
    }

    /// Setup would make a second key for an account that has one somewhere.
    @Test func onlyAnAccountWithNoKeyAnywhereSeesSetup() async {
        let new = SessionHarness(accounts: ["no-salt"])
        await new.signIn("no-salt")
        #expect(new.session.screen == .setUp)
        // The unlock form is gone; an unlock call does nothing.
        await new.session.unlock(passphrase: "anything at all")
        #expect(new.session.screen == .setUp)

        let harness = SessionHarness(accounts: ["no-salt-with-vault"])
        await harness.signIn("no-salt-with-vault")
        #expect(harness.session.screen == .locked)
        await harness.session.unlock(passphrase: "anything at all")
        #expect(harness.session.screen == .locked)
        #expect(harness.session.unlockNoticeText == UnlockCopy.keyNotInTable)
        harness.session.useRecoveryKey()
        await harness.session.unlock(recoveryKey: Fixtures.web.vault.procedure("recovery-reset").recoveryKey)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.unlockNoticeText == UnlockCopy.keyNotInTable)
        // It opened nothing, so it used up no try.
        #expect(harness.session.lockoutSecondsRemaining == nil)
        for harness in [new, harness] {
            #expect(harness.session.keyHolder.isEmpty)
            #expect(harness.gateway.allWrites.isEmpty)
            #expect(harness.gateway.marked.isEmpty)
        }
    }

    @Test func anAccountWhoseRowIsGoneAfterTheScreenOpenedEndsInSetup() async {
        let harness = SessionHarness(accounts: ["unmigrated"])
        await harness.signIn("unmigrated")
        #expect(harness.session.screen == .locked)
        harness.stores["unmigrated"]!.metadata = [:]

        await harness.session.unlock(passphrase: harness.account("unmigrated").rightPassphrase)

        #expect(harness.session.screen == .setUp)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    /// A lost marker is left again by the next passphrase unlock.
    @Test func theMarkerForOlderAppsFollowsEachPassphraseUnlockAndNoWrongOne() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        await harness.session.unlock(passphrase: harness.account("migrated").wrongPassphrase)
        await harness.session.followUpsFinished()
        #expect(harness.gateway.marked.isEmpty)
        for _ in 0..<2 {
            await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
            await harness.session.followUpsFinished()
            harness.session.lock()
        }
        #expect(harness.gateway.marked == Array(repeating: harness.stores["migrated"]!.userId, count: 2))
    }

    @Test func anExpiredOrRevokedSessionAtLaunchLandsOnSignIn() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.gateway.restore(.failure(.sessionRejected))
        await harness.session.start()
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func aSessionTheServerRefusesOnTheFirstReadLandsOnSignIn() async {
        // The stored session looked fine, then the fresh read was refused (revoked).
        let harness = SessionHarness(accounts: ["migrated"])
        let store = harness.stores["migrated"]!
        harness.gateway.setSignedIn(store)
        harness.gateway.restore(.success(SignedInUser(id: store.userId)))
        harness.gateway.reads(.rejectSession)

        await harness.session.start()

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func aSessionRefusedDuringUnlockLandsOnSignInNotUnlocked() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        harness.gateway.reads(.rejectSession)

        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func anyOtherLaunchFailureLandsOnSignIn() async {
        let harness = SessionHarness(accounts: ["migrated"])
        harness.gateway.restore(.failure(.server(message: "Internal error")))
        await harness.session.start()
        #expect(harness.session.screen == .signIn)
    }

    @Test func withNoConfigurationNothingRuns() async {
        let session = AppSession(gateway: nil)
        #expect(session.screen == .notConfigured)
        await session.start()
        await session.signIn(email: "someone@example.invalid", password: "fake-password-1")
        await session.unlock(passphrase: "fake passphrase")
        session.lock()
        await session.signOut()
        #expect(session.screen == .notConfigured)
        #expect(session.keyHolder.isEmpty)
    }

    @Test func actionsFromTheWrongScreenDoNothing() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.session.start()
        #expect(harness.session.screen == .signIn)

        // Unlock and lock from sign-in.
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        harness.session.lock()
        #expect(harness.session.screen == .signIn)
        #expect(harness.gateway.readCount == 0)

        // Sign-in from the unlocked screen.
        await harness.signInAndUnlock("migrated")
        let signIns = harness.gateway.signInCount
        await harness.session.signIn(email: harness.account("migrated").email, password: VaultVectors.Account.password)
        #expect(harness.gateway.signInCount == signIns)
        #expect(harness.session.screen == .unlocked)

        // A second unlock while unlocked.
        let reads = harness.gateway.readCount
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        #expect(harness.gateway.readCount == reads)
    }

    @Test func backgroundOnTheSignInScreenDoesNothingOnReturn() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.session.start()
        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(5 * 60 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .signIn)
    }

    @Test func anEmptyPassphraseIsNotTried() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        let reads = harness.gateway.readCount
        await harness.session.unlock(passphrase: "")
        #expect(harness.session.unlockNoticeText == "Please enter your passphrase")
        #expect(harness.gateway.readCount == reads)
    }

    @Test func aFailedSignInLeavesNothingSignedIn() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.session.start()
        await harness.session.signIn(email: harness.account("migrated").email, password: "not-the-password")
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.session.signInError == "Invalid email or password")
    }
}

@MainActor
@Suite("Session: unlock outcomes")
struct SessionUnlockOutcomeTests {
    @Test(arguments: ["migrated", "migrated-with-recovery-wrap", "damaged-wrap-valid-legacy", "malformed-vault-valid-legacy", "rewrapped"])
    func unlocksAndHoldsTheKeysTheWebDerives(name: String) async {
        let harness = SessionHarness(accounts: [name])
        let account = harness.account(name)
        await harness.signInAndUnlock(name)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.userId == uuid(account.userId))
        #expect(harness.session.keyHolder.keys.map(hex) == account.attempts.first { $0.result == "unlocked" }?.masterKeyHex)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test(arguments: [
        "unmigrated-unknown-key-check-version",
        "unmigrated-missing-key-check",
        "unmigrated-empty-key-check-iv",
        "malformed-vault-unknown-key-check-version",
    ])
    func brokenKeyCheckMetadataShowsTheWebsText(name: String) async {
        let harness = SessionHarness(accounts: [name])
        let account = harness.account(name)
        let webError = account.attempts.first { $0.result == "error" }?.error
        await harness.signIn(name)
        #expect(harness.session.screen == .locked)

        await harness.session.unlock(passphrase: account.attempts[0].passphrase)

        #expect(harness.session.screen == .locked)
        #expect(harness.session.unlockNoticeText == webError.map { "Unlock failed: \($0)" })
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.gateway.allWrites.isEmpty)
        // Not a wrong passphrase: no lockout count.
        #expect(harness.session.lockoutSecondsRemaining == nil)
    }

    @Test func anInvalidSaltHasItsOwnState() async {
        let harness = SessionHarness(accounts: ["unmigrated"])
        harness.stores["unmigrated"]!.metadata["encryption_salt"] = .string("not base64 at all!")
        await harness.signIn("unmigrated")
        await harness.session.unlock(passphrase: harness.account("unmigrated").rightPassphrase)
        #expect(harness.session.unlockNoticeText == UnlockCopy.invalidSalt)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func noConnectionDuringUnlockSaysSo() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        harness.gateway.reads(.network)
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        #expect(harness.session.unlockNoticeText == "Unlock failed: Network error. Please check your connection")
        #expect(harness.session.screen == .locked)
        #expect(harness.session.lockoutSecondsRemaining == nil)
    }

    @Test func aRestoredSessionOfflineShowsTheUnlockScreen() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let store = harness.stores["migrated"]!
        harness.gateway.setSignedIn(store)
        harness.gateway.restore(.success(SignedInUser(id: store.userId)))
        harness.gateway.reads(.network)
        await harness.session.start()
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
    }

    @Test func lockThenUnlockAgainWorks() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        harness.session.lock()
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.gateway.allWrites.isEmpty)
    }
}

@Suite("Session: sign-in error text")
struct SignInErrorTextTests {
    // The web's sanitizeErrorMessage, case by case.
    @Test(arguments: [
        ("Invalid login credentials", "Invalid email or password"),
        ("invalid email or password", "Invalid email or password"),
        ("Email not confirmed", "Please confirm your email before signing in"),
        ("Request rate limit reached", "Too many attempts. Please try again later"),
        ("Too Many Requests", "Too many attempts. Please try again later"),
        ("network down", "Network error. Please check your connection"),
        ("Failed to fetch", "Network error. Please check your connection"),
        ("Database error querying schema", "An error occurred. Please try again"),
        ("Something the web never saw", "An error occurred. Please try again"),
        ("", "An error occurred. Please try again"),
    ])
    func serverMessagesMapToTheWebsText(message: String, expected: String) {
        #expect(SignInErrorText.text(for: AuthGatewayError.server(message: message)) == expected)
    }

    @Test func otherErrorsMapToTheGenericOrNetworkLine() {
        #expect(SignInErrorText.text(for: AuthGatewayError.network) == "Network error. Please check your connection")
        #expect(SignInErrorText.text(for: AuthGatewayError.sessionRejected) == "An error occurred. Please try again")
        #expect(SignInErrorText.text(for: CancellationError()) == "An error occurred. Please try again")
    }
}

// Races found in review of PR 335. Each test fails on the code before the fix.
@MainActor
@Suite("Session: races")
struct SessionRaceTests {
    @Test func aSignInWaitsUntilTheServerSignOutHasFinished() async {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        let gate = Gate()
        harness.gateway.gateInSignOut = gate
        let session = harness.session

        let signingOut = Task { await session.signOut() }
        await gate.untilArrived()
        #expect(session.screen == .signIn)
        #expect(session.keyHolder.isEmpty)

        let signIns = harness.gateway.signInCount
        let signingIn = Task { await session.signIn(email: harness.account("migrated").email, password: VaultVectors.Account.password) }
        for _ in 0..<20 { await Task.yield() }
        #expect(harness.gateway.signInCount == signIns, "no sign-in reaches the server while the logout runs")
        #expect(session.isWorking)

        await gate.open()
        await signingOut.value
        await signingIn.value
        #expect(harness.gateway.signInCount == signIns + 1)
        #expect(session.screen == .locked)
        #expect(!session.isWorking)
    }

    @Test func aLateSetUpCheckThatFailsDoesNotSignOutAnUnlockedUser() async {
        let harness = SessionHarness(accounts: ["migrated"])
        // Read 1 is the setup check when the unlock screen opens. It waits, then reports
        // the session refused, as a stale answer would.
        let gate = Gate()
        harness.gateway.gateForRead[1] = gate
        harness.gateway.behaviourForRead[1] = .rejectSession
        await harness.session.start()
        let session = harness.session
        let signingIn = Task {
            await session.signIn(email: harness.account("migrated").email, password: VaultVectors.Account.password)
        }
        await gate.untilArrived()
        #expect(session.screen == .locked)

        await session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        #expect(session.screen == .unlocked)
        await gate.open()
        await signingIn.value

        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys != nil)
    }

    @Test func aSetUpCheckThatFinishesDuringAnUnlockLeavesNothingRunning() async {
        let harness = SessionHarness(accounts: ["no-salt"])
        let setUpCheck = Gate()
        let unlockRead = Gate()
        harness.gateway.gateForRead[1] = setUpCheck
        harness.gateway.gateForRead[2] = unlockRead
        await harness.session.start()
        let session = harness.session
        let signingIn = Task {
            await session.signIn(email: harness.account("no-salt").email, password: VaultVectors.Account.password)
        }
        await setUpCheck.untilArrived()
        let unlocking = Task { await session.unlock(passphrase: "a passphrase this account never set") }
        await unlockRead.untilArrived()
        #expect(session.isWorking)

        await setUpCheck.open()
        await signingIn.value
        await unlockRead.open()
        await unlocking.value

        #expect(session.screen == .setUp)
        #expect(!session.isWorking, "the screen is not left busy")
        #expect(session.keyHolder.isEmpty)
    }

    @Test func startRunsOnceEvenWhenCalledTwice() async {
        let harness = SessionHarness(accounts: ["migrated"])
        let store = harness.stores["migrated"]!
        harness.gateway.setSignedIn(store)
        harness.gateway.restore(.success(SignedInUser(id: store.userId)))
        let gate = Gate()
        harness.gateway.gateForRestore[1] = gate
        let session = harness.session

        let first = Task { await session.start() }
        await gate.untilArrived()
        await session.start()
        await session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        await gate.open()
        await first.value
        await session.unlock(passphrase: harness.account("migrated").rightPassphrase)

        #expect(harness.gateway.restoreCount == 1)
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys != nil)
    }
}

// Session 165-3 made `MasterKey` zeroable memory. Every way out of the unlocked state
// wipes the key, so a reference taken earlier is useless afterwards.
@MainActor
@Suite("Session: the held key is wiped")
struct SessionKeyWipeTests {
    private static func expectWiped(_ key: MasterKey, _ comment: Comment) {
        #expect(key.isWiped, comment)
        #expect(throws: KeyMemoryError.wiped) { _ = try key.encryptionKey }
        #expect(throws: KeyMemoryError.wiped) { _ = try key.hashKey }
    }

    private static func heldKey(_ harness: SessionHarness) -> MasterKey? {
        let key = harness.session.keyHolder.keys
        #expect(key != nil)
        #expect(key?.isWiped == false)
        return key
    }

    @Test func manualLockWipesTheHeldKey() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        let key = try #require(Self.heldKey(harness))

        harness.session.lock()

        Self.expectWiped(key, "lock")
    }

    @Test func signOutWipesTheHeldKey() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        let key = try #require(Self.heldKey(harness))

        await harness.session.signOut()

        Self.expectWiped(key, "sign-out")
    }

    @Test func autoLockWipesTheHeldKey() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        let key = try #require(Self.heldKey(harness))

        harness.session.didEnterBackground()
        harness.clock.advance(by: AppSession.defaultAutoLockAfter)
        harness.session.didBecomeActive()

        #expect(harness.session.screen == .locked)
        Self.expectWiped(key, "auto-lock")
    }

    @Test func autoLockJustUnderTheTimeDoesNotWipe() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        let key = try #require(Self.heldKey(harness))

        harness.session.didEnterBackground()
        harness.clock.advance(by: AppSession.defaultAutoLockAfter - .seconds(1))
        harness.session.didBecomeActive()

        #expect(!key.isWiped)
        #expect(harness.session.keyHolder.keys === key)
    }

    @Test func aLockDuringARunningUnlockWipesTheKeysItWouldHaveHeld() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let session = harness.session
        let passphrase = harness.account("migrated").rightPassphrase

        let unlocking = Task { await session.unlock(passphrase: passphrase) }
        await gate.untilArrived()
        session.lock()
        await gate.open()
        await unlocking.value

        #expect(session.keyHolder.isEmpty)
        let unlocked = try #require(harness.unlocks.all.first)
        Self.expectWiped(unlocked.keys, "dropped unlock")
    }

    @Test func aSignOutDuringARunningUnlockWipesTheKeysItWouldHaveHeld() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signIn("migrated")
        let gate = Gate()
        harness.gateway.gateAfterRead = gate
        let session = harness.session
        let passphrase = harness.account("migrated").rightPassphrase

        let unlocking = Task { await session.unlock(passphrase: passphrase) }
        await gate.untilArrived()
        await session.signOut()
        await gate.open()
        await unlocking.value

        #expect(session.keyHolder.isEmpty)
        let unlocked = try #require(harness.unlocks.all.first)
        Self.expectWiped(unlocked.keys, "dropped unlock")
    }

    @Test func aKeyHandedOutBeforeTheLockCannotBeUsedAfterIt() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        let key = try #require(Self.heldKey(harness))
        let userId = try #require(harness.session.user?.id)
        let sealed = try KeyCheck.create(keys: key, userId: userId)
        #expect(KeyCheck.verify(
            keys: key, keyCheck: sealed.keyCheck, keyCheckIv: sealed.keyCheckIv,
            userId: userId, format: sealed.format))

        harness.session.lock()

        #expect(!KeyCheck.verify(
            keys: key, keyCheck: sealed.keyCheck, keyCheckIv: sealed.keyCheckIv,
            userId: userId, format: sealed.format))
        #expect(throws: KeyMemoryError.wiped) { _ = try KeyCheck.create(keys: key, userId: userId) }
    }

    @Test func unlockingAgainAfterALockHoldsAFreshKey() async throws {
        let harness = SessionHarness(accounts: ["migrated"])
        await harness.signInAndUnlock("migrated")
        let first = try #require(Self.heldKey(harness))
        harness.session.lock()

        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)

        let second = try #require(harness.session.keyHolder.keys)
        #expect(second !== first)
        #expect(!second.isWiped)
        #expect(first.isWiped)
        let account = harness.account("migrated")
        #expect(hex(second) == account.attempts.first { $0.result == "unlocked" }?.masterKeyHex)
    }

    @Test(arguments: ["unmigrated", "unmigrated-v1-key-check"])
    func theFollowUpTicketsAreWipedAndTheHeldKeyIsNot(name: String) async throws {
        let harness = SessionHarness(accounts: [name])
        await harness.signInAndUnlock(name)
        #expect(harness.session.screen == .unlocked)
        let unlocked = try #require(harness.unlocks.all.first)
        let tickets = [unlocked.followUp.migration?.master, unlocked.followUp.legacyKeyCheckUpgrade?.keys]
            .compactMap { $0 }
        #expect(!tickets.isEmpty, "this account should come with a follow-up ticket")
        for ticket in tickets {
            #expect(ticket.isWiped)
        }
        let held = try #require(harness.session.keyHolder.keys)
        #expect(!held.isWiped)
        #expect(tickets.allSatisfy { $0 !== held })
    }
}
