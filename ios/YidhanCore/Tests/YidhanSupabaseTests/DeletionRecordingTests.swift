import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-5: the deletion status, request and cancel, through the real AppSession, the real
// Supabase gateway and the recording client. The fake server models
// `confirm-sensitive-action` and the two RPCs (`DeletionTestKit.swift`). Every password,
// code and token is fake.
//
// Serialized: each test unlocks a vault (Argon2id).

private let account = DeletionAccounts.passwordUser
private let statusRead = "GET /rest/v1/account_deletion_requests?select=*&user_id=eq.\(account.userId)"
private let confirmCall = "POST /functions/v1/confirm-sensitive-action"
private let requestCall = "POST /rest/v1/rpc/request_account_deletion"
private let cancelCall = "POST /rest/v1/rpc/cancel_account_deletion"
private let logout = "POST /auth/v1/logout?scope=global"

/// Everything sent after the sign-in and unlock.
private func sentAfterUnlock(_ recorder: Recorder) -> [String] {
    let all = recorder.requests.map(\.description)
    // Sign-in, the setup check, the passphrase unlock, the question about the marker.
    return Array(all.dropFirst(4))
}

@MainActor
@Suite("Account deletion", .serialized)
struct DeletionRecordingTests {
    @Test func aPasswordAccountRequestsDeletionAfterThePasswordThenSignsOut() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        let deletion = session.deletion

        await deletion.begin()
        guard case .explain(let release)? = deletion.step else {
            Issue.record("no Letting go step")
            return
        }
        #expect(abs(release.timeIntervalSinceNow - 14 * 86_400) < 60)
        deletion.continueToConfirm()
        #expect(deletion.step == .confirm(DeletionIdentity(method: .password, email: account.email), codeSent: false))
        // Nothing requested yet: only the status read.
        #expect(recorder.deletionCalls == ["status"])

        await deletion.confirm(secret: VectorAccounts.password)

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(sentAfterUnlock(recorder) == [statusRead, confirmCall, requestCall, logout])
        let row = try #require(recorder.server.deletionRow(for: account.userId))
        #expect(row["status"] == .string("pending"))
        // As on the web: signed out, with the date on the sign-in screen.
        #expect(session.screen == .signIn)
        #expect(session.keyHolder.isEmpty)
        let banner = try #require(deletion.banner)
        #expect(banner.hasPrefix("Your account will be deleted on "))
        #expect(!banner.contains(VectorAccounts.password))
        // The password went out once, in the function's body, and nowhere else.
        #expect(recorder.requests.filter { $0.bodyText.contains(VectorAccounts.password) }.map(\.path) == ["/auth/v1/token", "/functions/v1/confirm-sensitive-action"])
    }

    @Test func anOAuthAccountGetsAnEmailedCodeAndNeverAPasswordField() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder, provider: "google")
        let deletion = session.deletion

        await deletion.begin()
        deletion.continueToConfirm()
        let identity = DeletionIdentity(method: .emailCode(providerLabel: "Google"), email: account.email)
        #expect(deletion.step == .confirm(identity, codeSent: false))
        // No code sent yet: Confirm does nothing.
        await deletion.confirm(secret: "123456")
        #expect(recorder.deletionCalls == ["status"])

        await deletion.sendCode()
        #expect(deletion.step == .confirm(identity, codeSent: true))
        let code = try #require(recorder.server.emailedCode(for: account.userId))
        await deletion.confirm(secret: " \(code) ")

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(sentAfterUnlock(recorder) == [statusRead, confirmCall, confirmCall, requestCall, logout])
        #expect(recorder.deletionCalls == ["status", "confirm email_otp_start", "confirm email_otp_verify", "request"])
        #expect(recorder.server.deletionRow(for: account.userId)?["status"] == .string("pending"))
        #expect(session.screen == .signIn)
    }

    @Test func stayCancelsAndTheAccountKeepsWorking() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        let keys = try #require(session.keyHolder.keys)
        // A request made on another device.
        recorder.server.setDeletionRow(FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(5 * 86_400)), for: account.userId)

        await session.deletion.refresh()
        guard case .pending(let pending) = session.deletion.status else {
            Issue.record("no pending status")
            return
        }
        #expect(pending.daysRemaining(now: Date()) == 5)
        await session.deletion.stay()

        #expect(sentAfterUnlock(recorder) == [statusRead, cancelCall])
        #expect(recorder.server.deletionRow(for: account.userId)?["status"] == .string("cancelled"))
        #expect(session.deletion.status == .none)
        #expect(session.deletion.banner == DeletionCopy.welcomeHome)
        // Signed in, unlocked, the same keys, nothing cleared.
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys === keys)
        #expect(!keys.isWiped)
        #expect(session.user?.id.value == account.userId)
    }

    @Test func welcomeBackAfterSignInOffersStayAndContinueLettingGo() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        recorder.server.add(account)
        recorder.server.setDeletionRow(FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(86_400 - 60)), for: account.userId)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.deletion.checkAfterSignIn()
        let prompt = try #require(session.deletion.welcomeBack)
        #expect(DeletionCopy.deletedIn(days: prompt.daysRemaining(now: Date())) == "Deleted in 1 day, unless you choose Stay.")

        await session.deletion.continueLettingGo()
        #expect(session.screen == .signIn)
        #expect(session.deletion.welcomeBack == nil)
        #expect(!recorder.requests.contains { $0.path.hasPrefix("/rest/v1/rpc/") })
    }

    // MARK: Should not fire

    @Test(arguments: ["not the password", DeletionAccounts.passwordUser.email])
    func aWrongPasswordOrTheTypedEmailRequestsNothing(secret: String) async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        await session.deletion.confirm(secret: secret)

        #expect(sentAfterUnlock(recorder) == [statusRead, confirmCall])
        #expect(session.deletion.error == DeletionCopy.wrongSecret)
        #expect(recorder.server.deletionRow(for: account.userId) == nil)
        #expect(session.screen == .unlocked)
        #expect(!session.keyHolder.isEmpty)
    }

    @Test func aWrongCodeRequestsNothing() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder, provider: "github")
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        await session.deletion.sendCode()
        let code = try #require(recorder.server.emailedCode(for: account.userId))
        await session.deletion.confirm(secret: code == "000000" ? "111111" : "000000")
        #expect(session.deletion.error == DeletionCopy.wrongSecret)
        #expect(recorder.deletionCalls == ["status", "confirm email_otp_start", "confirm email_otp_verify"])
        #expect(recorder.server.deletionRow(for: account.userId) == nil)
        #expect(session.screen == .unlocked)
    }

    @Test func aPasswordForAnOAuthAccountIsNotAccepted() async throws {
        // The server's check: an OAuth account has no password, so a password never
        // mints a token for it, whatever is typed.
        let recorder = Recorder(policy: DeletionPolicy())
        recorder.server.add(FakeSupabaseServer.Account(email: account.email, password: VectorAccounts.password, userId: account.userId, metadata: account.metadata, provider: "google"))
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: VectorAccounts.password)
        let deletion = try #require(gateway.accountDeletion)
        await #expect(throws: AccountDeletionError.verificationFailed) {
            _ = try await deletion.confirm(password: VectorAccounts.password, for: LowercaseUUID(account.userId)!)
        }
    }

    @Test func anExpiredTokenIsRefusedAndTheAppStaysSignedIn() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        // The token is minted, then the request waits past its ten minutes.
        let held = HeldReply()
        recorder.server.holdNextPost(to: "/rest/v1/rpc/request_account_deletion", held)
        let confirm = Task { await session.deletion.confirm(secret: VectorAccounts.password) }
        await held.untilArrived()
        recorder.server.advanceDeletionClock(by: 601)
        held.open()
        await confirm.value

        #expect(session.deletion.error == DeletionCopy.confirmationRefused)
        #expect(recorder.server.deletionRow(for: account.userId) == nil)
        #expect(session.screen == .unlocked)
        #expect(!session.keyHolder.isEmpty)
        #expect(!recorder.requests.contains { $0.path == "/auth/v1/logout" })
    }

    @Test func afterARefusedTokenTheNextConfirmAsksTheServerAgain() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        recorder.server.scriptDeletion(path: "/rest/v1/rpc/request_account_deletion", .json(status: 403, ["code": .string("42501"), "message": .string("Fresh confirmation is required to request account deletion.")]))
        await session.deletion.confirm(secret: VectorAccounts.password)
        #expect(session.deletion.error == DeletionCopy.confirmationRefused)
        await session.deletion.confirm(secret: VectorAccounts.password)
        // A new check of the password, a new token, and that token in the request.
        #expect(recorder.deletionCalls == ["status", "confirm password", "request", "confirm password", "request"])
        let tokens = recorder.server.issuedTokens
        let sent = recorder.requests.filter { $0.path == "/rest/v1/rpc/request_account_deletion" }.map(\.bodyText)
        try #require(tokens.count == 2 && sent.count == 2)
        #expect(tokens[0] != tokens[1])
        #expect(sent[1].contains(tokens[1]) && !sent[1].contains(tokens[0]))
        #expect(session.screen == .signIn)
    }

    enum LockKind: String, CaseIterable { case manual, autoLock }

    private func lockApp(_ session: AppSession, _ kind: LockKind, clock: WriteTestClock) {
        switch kind {
        case .manual:
            session.lock()
        case .autoLock:
            session.didEnterBackground()
            clock.advance(by: AppSession.defaultAutoLockAfter)
            session.didBecomeActive()
        }
        #expect(session.screen == .locked)
    }

    /// A lock while the password check is on the wire: the token it brings back goes
    /// nowhere, the request is never sent, and the sheet is gone after the next unlock.
    @Test(arguments: LockKind.allCases)
    func aLockMidConfirmSendsNoRequestAndLeavesNoStep(kind: LockKind) async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let clock = WriteTestClock()
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder, clock: clock)
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        let held = HeldReply()
        recorder.server.holdNextPost(to: "/functions/v1/confirm-sensitive-action", held)
        let confirm = Task { await session.deletion.confirm(secret: VectorAccounts.password) }
        await held.untilArrived()
        lockApp(session, kind, clock: clock)
        #expect(session.deletion.step == nil)
        #expect(!session.deletion.isWorking)
        held.open()
        await confirm.value

        #expect(recorder.deletionCalls == ["status", "confirm password"])
        #expect(recorder.server.deletionRow(for: account.userId) == nil)
        #expect(session.deletion.step == nil)
        #expect(session.deletion.error == nil)
        #expect(!session.deletion.isWorking)
        #expect(session.screen == .locked)
        #expect(session.user?.id.value == account.userId)
        #expect(!recorder.requests.contains { $0.path == "/auth/v1/logout" })
        // Unlock again: Settings opens with no stale sheet, and a new flow works.
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        #expect(session.deletion.step == nil)
        await session.deletion.begin()
        #expect(session.deletion.step != nil)
    }

    /// A lock with "Letting go" or "Confirm it's you" open, or while the status is read
    /// for it: the flow closes and nothing it was waiting for opens it again.
    @Test(arguments: LockKind.allCases)
    func aLockClosesAnOpenSheetAndALateBeginOpensNothing(kind: LockKind) async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let clock = WriteTestClock()
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder, clock: clock)
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        lockApp(session, kind, clock: clock)
        #expect(session.deletion.step == nil)

        await session.unlock(passphrase: account.rightPassphrase)
        let held = HeldReply()
        recorder.server.holdNextDeletionStatusRead(held)
        let begin = Task { await session.deletion.begin() }
        await held.untilArrived()
        lockApp(session, kind, clock: clock)
        held.open()
        await begin.value
        #expect(session.deletion.step == nil)
        #expect(!session.deletion.isWorking)
    }

    /// Welcome back works on the unlock screen: Stay and Continue letting go.
    @Test func welcomeBackWorksWhileLockedAndALockDoesNotCloseIt() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let clock = WriteTestClock()
        recorder.server.add(account)
        recorder.server.setDeletionRow(FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(3 * 86_400)), for: account.userId)
        let session = AppSession(gateway: recorder.gateway(), now: clock.now)
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        #expect(session.screen == .locked)
        await session.deletion.checkAfterSignIn()
        #expect(session.deletion.welcomeBack != nil)
        // A lock on the unlock screen (it moves the epoch) leaves the prompt up.
        session.lock()
        #expect(session.deletion.welcomeBack != nil)

        let held = HeldReply()
        recorder.server.holdNextPost(to: "/rest/v1/rpc/cancel_account_deletion", held)
        let stay = Task { await session.deletion.stay() }
        await held.untilArrived()
        session.lock()
        held.open()
        await stay.value
        #expect(session.deletion.welcomeBack == nil)
        #expect(session.deletion.banner == DeletionCopy.welcomeHome)
        #expect(recorder.server.deletionRow(for: account.userId)?["status"] == .string("cancelled"))
        #expect(session.screen == .locked)
        #expect(!session.deletion.isWorking)
    }

    @Test func continueLettingGoWorksWhileLocked() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        recorder.server.add(account)
        recorder.server.setDeletionRow(FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(3 * 86_400)), for: account.userId)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.deletion.checkAfterSignIn()
        session.lock()
        #expect(session.deletion.welcomeBack != nil)
        await session.deletion.continueLettingGo()
        #expect(session.screen == .signIn)
        #expect(recorder.server.deletionRow(for: account.userId)?["status"] == .string("pending"))
    }

    /// A status read that started before Stay and answers after it never brings back
    /// Welcome back or the pending status.
    @Test func aSlowStatusReadAfterStayChangesNothing() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        recorder.server.add(account)
        recorder.server.setDeletionRow(FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(3 * 86_400)), for: account.userId)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)

        // The sign-in check, slow on the network, still reads "pending".
        let held = HeldReply()
        recorder.server.holdNextDeletionStatusRead(held)
        let slow = Task { await session.deletion.checkAfterSignIn() }
        await held.untilArrived()
        // Meanwhile Settings reads it again and Stay cancels it.
        await session.deletion.refresh()
        await session.deletion.stay()
        #expect(session.deletion.status == .none)
        held.open()
        await slow.value

        #expect(session.deletion.status == .none)
        #expect(session.deletion.welcomeBack == nil)
        #expect(recorder.server.deletionRow(for: account.userId)?["status"] == .string("cancelled"))
    }

    /// When the server refuses cancel with Postgres 55000 (processing started or app data
    /// already deleted), Stay shows `DeletionCopy.alreadyProcessing` rather than telling
    /// the reader to try again, and leaves Welcome back in place.
    @Test func stayShowsAlreadyProcessingWhenCancelIsRefusedWith55000() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        recorder.server.add(account)
        recorder.server.setDeletionRow(
            FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(-60)),
            for: account.userId
        )
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.rightPassphrase)
        await session.deletion.checkAfterSignIn()
        #expect(session.deletion.welcomeBack != nil)

        recorder.server.scriptDeletion(
            path: "/rest/v1/rpc/cancel_account_deletion",
            .json(status: 400, [
                "code": .string("55000"),
                "message": .string("Account deletion is already being processed."),
            ])
        )
        await session.deletion.stay()

        #expect(session.deletion.error == DeletionCopy.alreadyProcessing)
        #expect(session.deletion.welcomeBack != nil)
        #expect(session.deletion.banner == nil)
    }

    /// The emailed code is used up once it is accepted. If the request then fails, the
    /// step offers a new code, as the web starts again at "Send code".
    @Test func aFailedRequestAfterTheCodeOffersANewCode() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder, provider: "google")
        let deletion = session.deletion
        await deletion.begin()
        deletion.continueToConfirm()
        await deletion.sendCode()
        let identity = DeletionIdentity(method: .emailCode(providerLabel: "Google"), email: account.email)
        recorder.server.scriptDeletion(path: "/rest/v1/rpc/request_account_deletion", .json(status: 500, ["message": .string("fake failure")]))
        let code = try #require(recorder.server.emailedCode(for: account.userId))
        await deletion.confirm(secret: code)
        #expect(deletion.error == DeletionCopy.generic)
        #expect(deletion.step == .confirm(identity, codeSent: false))
        #expect(!deletion.isWorking)

        // A new code, then the request goes through.
        await deletion.sendCode()
        #expect(deletion.step == .confirm(identity, codeSent: true))
        let second = try #require(recorder.server.emailedCode(for: account.userId))
        await deletion.confirm(secret: second)
        #expect(recorder.server.deletionRow(for: account.userId)?["status"] == .string("pending"))
        #expect(session.screen == .signIn)
    }

    /// A wrong code is not used up: the step keeps the code field.
    @Test func aWrongCodeKeepsTheCodeField() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder, provider: "google")
        let deletion = session.deletion
        await deletion.begin()
        deletion.continueToConfirm()
        await deletion.sendCode()
        await deletion.confirm(secret: "000000")
        #expect(deletion.step == .confirm(DeletionIdentity(method: .emailCode(providerLabel: "Google"), email: account.email), codeSent: true))
    }

    /// A gateway that answers a confirmation for someone else: nothing is requested,
    /// and the sheet is not left busy.
    @Test func aConfirmationForAnotherUserRequestsNothingAndIsNotLeftBusy() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        recorder.server.add(account)
        let gateway = recorder.gateway()
        let session = AppSession(gateway: gateway)
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.rightPassphrase)
        let real = try #require(gateway.accountDeletion)
        let model = AccountDeletionModel(gateway: OtherUserConfirmation(base: real))
        model.session = session
        await model.begin()
        model.continueToConfirm()
        await model.confirm(secret: VectorAccounts.password)
        #expect(!model.isWorking)
        #expect(model.error == DeletionCopy.generic)
        #expect(recorder.deletionCalls == ["status", "confirm password"])
        #expect(session.screen == .unlocked)
    }

    @Test func noTokenAReusedTokenAndAnotherUsersTokenAreRefused() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let other = VectorAccounts.named("migrated-other-user")
        recorder.server.add(account)
        recorder.server.add(other)
        let userId = LowercaseUUID(account.userId)!
        let otherId = LowercaseUUID(other.userId)!

        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: VectorAccounts.password)
        let deletion = try #require(gateway.accountDeletion)

        // No token, and a token too short to be one.
        for token in ["", "short"] {
            await #expect(throws: AccountDeletionError.confirmationRefused) {
                _ = try await deletion.requestDeletion(with: DeletionConfirmation(userId: userId, token: token, expiresAt: nil))
            }
        }
        // A real token, used twice. The cancel in between makes the second a fresh request
        // if the token were still good.
        let confirmation = try await deletion.confirm(password: VectorAccounts.password, for: userId)
        _ = try await deletion.requestDeletion(with: confirmation)
        _ = try await deletion.cancelDeletion(for: userId)
        await #expect(throws: AccountDeletionError.confirmationRefused) {
            _ = try await deletion.requestDeletion(with: confirmation)
        }
        #expect(recorder.server.deletionRow(for: account.userId)?["status"] == .string("cancelled"))

        // Another user's token. Signed in as the other user, a confirmation for the first
        // is never sent; sent anyway under the other's name, the server refuses it.
        let fresh = try await deletion.confirm(password: VectorAccounts.password, for: userId)
        await gateway.signOut()
        _ = try await gateway.signIn(email: other.email, password: VectorAccounts.password)
        let before = recorder.requests.count
        await #expect(throws: AccountDeletionError.accountChanged) {
            _ = try await deletion.requestDeletion(with: fresh)
        }
        #expect(recorder.requests.count == before)
        await #expect(throws: AccountDeletionError.confirmationRefused) {
            _ = try await deletion.requestDeletion(with: DeletionConfirmation(userId: otherId, token: fresh.token, expiresAt: nil))
        }
        #expect(recorder.server.deletionRow(for: other.userId) == nil)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func aDoubleTapSendsOneRequest() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        let held = HeldReply()
        recorder.server.holdNextPost(to: "/functions/v1/confirm-sensitive-action", held)
        let first = Task { await session.deletion.confirm(secret: VectorAccounts.password) }
        await held.untilArrived()
        await session.deletion.confirm(secret: VectorAccounts.password)
        await session.deletion.begin()
        held.open()
        await first.value
        #expect(recorder.deletionCalls == ["status", "confirm password", "request"])
    }

    @Test func aRequestWhileOneIsPendingShowsTheStatusAndSendsNothing() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        recorder.server.setDeletionRow(FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(3 * 86_400)), for: account.userId)
        await session.deletion.begin()
        #expect(session.deletion.step == nil)
        guard case .pending = session.deletion.status else {
            Issue.record("the pending request was not shown")
            return
        }
        session.deletion.continueToConfirm()
        await session.deletion.confirm(secret: VectorAccounts.password)
        #expect(recorder.deletionCalls == ["status"])
        #expect(session.screen == .unlocked)
    }

    enum Late: String, CaseIterable { case request, cancel }

    @Test(arguments: Late.allCases)
    func aResultArrivingAfterASwitchChangesNothingForTheNewUser(late: Late) async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        let other = VectorAccounts.named("migrated-other-user")
        recorder.server.add(other)
        let held = HeldReply()
        let task: Task<Void, Never>
        switch late {
        case .request:
            await session.deletion.begin()
            session.deletion.continueToConfirm()
            recorder.server.holdNextPost(to: "/rest/v1/rpc/request_account_deletion", held)
            task = Task { await session.deletion.confirm(secret: VectorAccounts.password) }
        case .cancel:
            recorder.server.setDeletionRow(FakeSupabaseServer.pendingRow(userId: account.userId, releaseAt: Date().addingTimeInterval(86_400)), for: account.userId)
            await session.deletion.refresh()
            recorder.server.holdNextPost(to: "/rest/v1/rpc/cancel_account_deletion", held)
            task = Task { await session.deletion.stay() }
        }
        await held.untilArrived()
        await session.signOut()
        // The other account's vault is one this test cannot open; signed in is enough.
        await session.signIn(email: other.email, password: VectorAccounts.password)
        #expect(session.screen == .locked)
        let logoutsBefore = recorder.requests.filter { $0.path == "/auth/v1/logout" }.count
        held.open()
        await task.value

        // The new user: still signed in, nothing shown, nothing sent.
        #expect(session.screen == .locked)
        #expect(session.user?.id.value == other.userId)
        #expect(session.deletion.banner == nil)
        #expect(session.deletion.status == .unknown)
        #expect(session.deletion.step == nil)
        #expect(session.deletion.error == nil)
        #expect(recorder.requests.filter { $0.path == "/auth/v1/logout" }.count == logoutsBefore)
        #expect(recorder.server.deletionRow(for: other.userId) == nil)
    }

    @Test func aFailedRequestClearsNothingOnTheDevice() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let storage = InMemoryAuthStorage()
        let base = DeletionAccounts.passwordUser
        recorder.server.add(base)
        let session = AppSession(gateway: recorder.gateway(storage: storage))
        let keychain = MemoryKeychain()
        let defaults = SuiteDefaults()
        session.attachBiometric(BiometricUnlock(keychain: keychain, defaults: defaults.defaults))
        await session.start()
        await session.signIn(email: base.email, password: VectorAccounts.password)
        await session.unlock(passphrase: base.rightPassphrase)
        await session.followUpsFinished()
        await session.setBiometricUnlock(true)
        #expect(keychain.item(base.userId) != nil)
        let keys = try #require(session.keyHolder.keys)

        await session.deletion.begin()
        session.deletion.continueToConfirm()
        recorder.server.scriptDeletion(path: "/rest/v1/rpc/request_account_deletion", .json(status: 500, ["message": .string("fake failure")]))
        await session.deletion.confirm(secret: VectorAccounts.password)

        #expect(session.deletion.error == DeletionCopy.generic)
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys === keys)
        #expect(!storage.isEmpty)
        #expect(keychain.item(base.userId) != nil)
        #expect(!recorder.requests.contains { $0.path == "/auth/v1/logout" })
    }

    @Test func theServersTextNeverReachesTheScreen() async throws {
        let recorder = Recorder(policy: DeletionPolicy())
        let session = await DeletionAccounts.signedInAndUnlocked(recorder: recorder)
        await session.deletion.begin()
        session.deletion.continueToConfirm()
        recorder.server.scriptDeletion(path: "/functions/v1/confirm-sensitive-action", .json(status: 500, ["error": .string("secret-server-detail")]))
        await session.deletion.confirm(secret: VectorAccounts.password)
        #expect(session.deletion.error == DeletionCopy.generic)
    }

    @Test func noOtherFlowMaySendADeletionCall() {
        // The read-only and metadata policies refuse every deletion call, so a flow that
        // sent one by mistake fails its own tests.
        for path in ["/functions/v1/confirm-sensitive-action", "/rest/v1/rpc/request_account_deletion", "/rest/v1/rpc/cancel_account_deletion"] {
            let request = RecordedRequest(method: "POST", path: path, query: [:], headers: [:], body: Data())
            #expect(ReadOnlyPolicy().violation(request) != nil)
            #expect(MetadataWritePolicy().violation(request) != nil)
        }
    }
}

@Suite("Deletion status parsing")
struct DeletionStatusParsingTests {
    @Test func postgresTimestampsAndRowsOfNulls() throws {
        let date = try #require(SupabaseAccountDeletion.date("2026-12-28T10:00:00.123456+00:00"))
        #expect(abs(date.timeIntervalSince1970 - 1_798_452_000.123) < 0.001)
        #expect(SupabaseAccountDeletion.date("2026-12-28T10:00:00Z") != nil)
        #expect(SupabaseAccountDeletion.date("2026-12-28T10:00:00.5+05:30") != nil)
        #expect(try SupabaseAccountDeletion.optionalRequest(from: Data("null".utf8)) == nil)
        #expect(try SupabaseAccountDeletion.optionalRequest(from: Data(#"{"user_id":null,"release_at":null}"#.utf8)) == nil)
    }

    @Test func activeMeansNotCancelledAndPendingProcessingOrFailed() {
        let release = Date()
        for (state, active) in [(AccountDeletionStatus.State.pending, true), (.processing, true), (.failed, true), (.cancelled, false), (.released, false)] {
            #expect(AccountDeletionStatus(state: state, releaseAt: release, cancelledAt: nil).isActive == active)
        }
        #expect(!AccountDeletionStatus(state: .pending, releaseAt: release, cancelledAt: release).isActive)
        #expect(!AccountDeletionStatus(state: nil, releaseAt: release, cancelledAt: nil).isActive)
    }

    @Test func theReauthMethodFollowsTheWeb() {
        #expect(DeletionIdentity.method(provider: "email", identityProviders: ["email"]) == .password)
        #expect(DeletionIdentity.method(provider: "google", identityProviders: []) == .emailCode(providerLabel: "Google"))
        #expect(DeletionIdentity.method(provider: "github", identityProviders: []) == .emailCode(providerLabel: "GitHub"))
        #expect(DeletionIdentity.method(provider: "email", identityProviders: ["email", "google"]) == .emailCode(providerLabel: "your sign-in provider"))
        #expect(DeletionIdentity.method(provider: nil, identityProviders: []) == .password)
    }

    @Test func aConfirmationNeverDescribesItsToken() {
        let confirmation = DeletionConfirmation(userId: LowercaseUUID(DeletionAccounts.passwordUser.userId)!, token: "fake-token-0123456789-0123456789-abc", expiresAt: nil)
        #expect(!"\(confirmation)".contains("fake-token"))
        #expect(!String(reflecting: confirmation).contains("fake-token"))
    }
}

/// Answers every confirmation for a different user id.
private struct OtherUserConfirmation: AccountDeletionGateway {
    let base: any AccountDeletionGateway
    private static let other = LowercaseUUID("0b1e5e75-0000-4000-8000-00000000beef")!

    func identity(for userId: LowercaseUUID) async throws -> DeletionIdentity { try await base.identity(for: userId) }
    func deletionStatus(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? { try await base.deletionStatus(for: userId) }
    func confirm(password: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation {
        let real = try await base.confirm(password: password, for: userId)
        return DeletionConfirmation(userId: Self.other, token: real.token, expiresAt: real.expiresAt)
    }
    func sendCode(for userId: LowercaseUUID) async throws { try await base.sendCode(for: userId) }
    func confirm(code: String, for userId: LowercaseUUID) async throws -> DeletionConfirmation { try await base.confirm(code: code, for: userId) }
    func requestDeletion(with confirmation: DeletionConfirmation) async throws -> AccountDeletionStatus { try await base.requestDeletion(with: confirmation) }
    func cancelDeletion(for userId: LowercaseUUID) async throws -> AccountDeletionStatus? { try await base.cancelDeletion(for: userId) }
}
