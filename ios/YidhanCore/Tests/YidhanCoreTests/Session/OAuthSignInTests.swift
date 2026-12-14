import Foundation
import Testing
@testable import YidhanCore

// 169-2, written first: where Google and GitHub sign-in must not fire. The session runs
// over `FakeAuthGateway`; the real gateway's PKCE flow is tested against the recording
// client in `YidhanSupabaseTests/OAuthRecordingTests.swift`. Every code and id is fake.

private let fakeCode = "0b5f8e2c-1d3a-4c6e-9f70-2a4b6c8d0e1f"

@Suite("OAuth callback: only the exact auth callback counts")
struct OAuthCallbackParseTests {
    @Test func theCallbackWithOneCodeIsACode() {
        #expect(OAuthCallback.parse(URL(string: "com.yidhan.app://auth-callback?code=\(fakeCode)")!) == .code(fakeCode))
        #expect(OAuthCallback.parse(URL(string: "com.yidhan.app://auth-callback/?code=\(fakeCode)")!) == .code(fakeCode))
        #expect(OAuthCallback.url.absoluteString == "com.yidhan.app://auth-callback")
    }

    @Test(arguments: [
        // Another scheme.
        "com.yidhan.app2://auth-callback?code=\(fakeCode)",
        "com.yidhan.ap://auth-callback?code=\(fakeCode)",
        "yidhan://auth-callback?code=\(fakeCode)",
        "https://auth-callback?code=\(fakeCode)",
        "https://yidhan.vercel.app/?code=\(fakeCode)",
        // Another host, including ones that only start the same.
        "com.yidhan.app://auth-callback-evil?code=\(fakeCode)",
        "com.yidhan.app://auth-callbackx?code=\(fakeCode)",
        "com.yidhan.app://auth-callback.example.test?code=\(fakeCode)",
        "com.yidhan.app://auth?code=\(fakeCode)",
        "com.yidhan.app://example.test?code=\(fakeCode)",
        "com.yidhan.app://?code=\(fakeCode)",
        // The right host with a path.
        "com.yidhan.app://auth-callback/x?code=\(fakeCode)",
        "com.yidhan.app://auth-callback/auth-callback?code=\(fakeCode)",
        "com.yidhan.app://auth-callback//?code=\(fakeCode)",
        // A port or a user.
        "com.yidhan.app://auth-callback:443?code=\(fakeCode)",
        "com.yidhan.app://someone@auth-callback?code=\(fakeCode)",
        "com.yidhan.app://someone:pw@auth-callback?code=\(fakeCode)",
        // No authority at all.
        "com.yidhan.app:auth-callback?code=\(fakeCode)",
        "com.yidhan.app:/auth-callback?code=\(fakeCode)",
    ])
    func anythingElseIsNotTheCallback(_ text: String) throws {
        let url = try #require(URL(string: text))
        #expect(OAuthCallback.parse(url) == .notTheCallback)
    }

    @Test(arguments: [
        "com.yidhan.app://auth-callback?error=access_denied&error_description=The+user+denied",
        "com.yidhan.app://auth-callback?error_description=Unverified+email",
        "com.yidhan.app://auth-callback?error_code=bad_oauth_state",
        // An error next to a code: the error wins, as in supabase-swift.
        "com.yidhan.app://auth-callback?code=\(fakeCode)&error=server_error",
        "com.yidhan.app://auth-callback?code=\(fakeCode)#error=server_error&error_description=x",
    ])
    func aCallbackThatCarriesAnErrorIsAnError(_ text: String) throws {
        #expect(OAuthCallback.parse(try #require(URL(string: text))) == .providerError)
    }

    @Test(arguments: [
        "com.yidhan.app://auth-callback",
        "com.yidhan.app://auth-callback?",
        "com.yidhan.app://auth-callback?code=",
        "com.yidhan.app://auth-callback?code",
        "com.yidhan.app://auth-callback?state=abc",
        // Two codes: which one? Neither.
        "com.yidhan.app://auth-callback?code=\(fakeCode)&code=\(fakeCode)",
        // A code that does not look like one.
        "com.yidhan.app://auth-callback?code=short",
        "com.yidhan.app://auth-callback?code=has%20a%20space%20inside",
        "com.yidhan.app://auth-callback?code=%3Cscript%3Ealert(1)%3C%2Fscript%3E",
        // A code only in the fragment: PKCE puts it in the query.
        "com.yidhan.app://auth-callback#code=\(fakeCode)",
        "com.yidhan.app://auth-callback#access_token=fake&refresh_token=fake",
    ])
    func aCallbackWithNoUsableCodeIsNoCode(_ text: String) throws {
        #expect(OAuthCallback.parse(try #require(URL(string: text))) == .noCode)
    }

    @Test func aVeryLongCodeIsRefused() throws {
        let long = String(repeating: "a", count: 513)
        #expect(OAuthCallback.parse(try #require(URL(string: "com.yidhan.app://auth-callback?code=\(long)"))) == .noCode)
    }

    @Test func onlyGoogleAndGitHubAreOfferedInTheWebsOrder() {
        #expect(OAuthProvider.allCases == [.google, .github])
        #expect(OAuthProvider.allCases.map(\.label) == ["Google", "GitHub"])
        // A name the app does not offer makes no provider, so nothing can ask for it.
        for name in ["apple", "azure", "facebook", "Google", "GITHUB", "", "google "] {
            #expect(OAuthProvider(rawValue: name) == nil, "\(name)")
        }
    }

    @Test func noErrorCaseCarriesText() {
        // Every case is a bare word: nothing of a URL, a code or a token can ride in one.
        let all: [OAuthSignInError] = [.cancelled, .alreadyRunning, .notOffered, .webSessionFailed, .providerError, .noCode, .notTheCallback, .codeAlreadyUsed, .interrupted]
        for error in all {
            #expect(!String(describing: error).contains(fakeCode))
            #expect(!String(describing: error).contains("://"))
        }
    }
}

@MainActor
@Suite("OAuth sign-in: where it should not fire")
struct OAuthSignInShouldNotFireTests {
    /// A harness whose Google and GitHub both sign in `name`.
    private func harness(_ names: [String], oauth name: String) -> SessionHarness {
        let harness = SessionHarness(accounts: names)
        let email = harness.account(name).email
        harness.gateway.oauthAccounts = [.google: email, .github: email]
        return harness
    }

    // MARK: Where it lands

    @Test(arguments: OAuthProvider.allCases)
    func aFinishedSignInLandsLockedLikeAPasswordSignInAndUnlocksNothing(provider: OAuthProvider) async {
        let harness = harness(["migrated"], oauth: "migrated")
        await harness.session.start()
        await harness.session.signIn(with: provider)

        #expect(harness.session.screen == .locked)
        #expect(harness.session.user?.id == harness.stores["migrated"]?.userId)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.library.notes.isEmpty)
        #expect(harness.session.isWorking == false)
        #expect(harness.session.oauthProvider == nil)
        #expect(harness.session.signInError == nil)
        // The setup check's one read. No write.
        #expect(harness.gateway.readCount == 1)
        #expect(harness.gateway.allWrites.isEmpty)
        #expect(harness.unlocks.all.isEmpty)
    }

    @Test func anAccountWithNoVaultLandsOnFinishSetup() async {
        let harness = harness(["no-salt"], oauth: "no-salt")
        await harness.session.start()
        await harness.session.signIn(with: .github)
        #expect(harness.session.screen == .needsWebSetup)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    // MARK: Cancel and errors

    @Test func aCancelSaysNothingAndCountsTowardNothing() async {
        let harness = harness(["migrated"], oauth: "migrated")
        harness.gateway.oauthError = OAuthSignInError.cancelled
        await harness.session.start()
        for _ in 1...6 {
            await harness.session.signIn(with: .google)
            #expect(harness.session.screen == .signIn)
            #expect(harness.session.signInError == nil)
            #expect(harness.session.isWorking == false)
            #expect(harness.session.oauthProvider == nil)
        }
        // Six cancels lock nothing out: the next sign-in and unlock work at once.
        harness.gateway.oauthError = nil
        await harness.session.signIn(with: .google)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.lockoutSecondsRemaining == nil)
        #expect(harness.session.unlockNotice == nil)
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
    }

    @Test func aCancelClearsAnEarlierErrorAndShowsNone() async {
        let harness = harness(["migrated"], oauth: "migrated")
        await harness.session.start()
        harness.gateway.oauthError = OAuthSignInError.providerError
        await harness.session.signIn(with: .github)
        #expect(harness.session.signInError == SignInErrorText.generic)
        harness.gateway.oauthError = OAuthSignInError.cancelled
        await harness.session.signIn(with: .github)
        #expect(harness.session.signInError == nil)
    }

    @Test(arguments: [
        (OAuthSignInError.providerError as any Error, SignInErrorText.generic),
        (OAuthSignInError.noCode, SignInErrorText.generic),
        (OAuthSignInError.notTheCallback, SignInErrorText.generic),
        (OAuthSignInError.codeAlreadyUsed, SignInErrorText.generic),
        (OAuthSignInError.webSessionFailed, SignInErrorText.generic),
        (OAuthSignInError.notOffered, SignInErrorText.generic),
        (AuthGatewayError.network, SignInErrorText.network),
        (AuthGatewayError.server(message: "Request rate limit reached"), SignInErrorText.rateLimited),
        (AuthGatewayError.server(message: "code challenge does not match previously saved code verifier"), SignInErrorText.generic),
    ])
    func anErrorChangesNothingButTheMessage(error: any Error, text: String) async {
        let harness = harness(["migrated"], oauth: "migrated")
        await harness.session.start()
        harness.gateway.oauthError = error
        await harness.session.signIn(with: .google)
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.session.signInError == text)
        #expect(harness.session.isWorking == false)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.gateway.readCount == 0)
    }

    @Test func aBackendWithNoOAuthRefusesBeforeAnything() async {
        // `AuthGateway`'s default: no sheet, no request.
        struct PasswordOnlyGateway: AuthGateway {
            func restoreSession() async throws -> SignedInUser? { nil }
            func signIn(email: String, password: String) async throws -> SignedInUser { throw AuthGatewayError.network }
            func signOut() async {}
            var metadataReader: any AccountMetadataReader { FakeAccountStore(userId: LowercaseUUID(UUID()), metadata: [:]) }
        }
        await #expect(throws: OAuthSignInError.notOffered) {
            _ = try await PasswordOnlyGateway().signIn(with: .google)
        }
        let session = AppSession(gateway: PasswordOnlyGateway())
        await session.start()
        await session.signIn(with: .github)
        #expect(session.screen == .signIn)
        #expect(session.signInError == SignInErrorText.generic)
    }

    // MARK: One at a time

    @Test func aSecondTapWhileAFlowRunsStartsNothing() async {
        let harness = harness(["migrated"], oauth: "migrated")
        let gate = Gate()
        harness.gateway.gateInOAuth = gate
        await harness.session.start()
        let first = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()
        #expect(harness.session.oauthProvider == .google)
        #expect(harness.session.isWorking)

        // In tasks, so a regression that lets a tap through waits at the same gate and
        // fails the count below instead of hanging the test.
        let taps = Task {
            await harness.session.signIn(with: .google)
            await harness.session.signIn(with: .github)
            await harness.session.signIn(email: harness.account("migrated").email, password: VaultVectors.Account.password)
        }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.gateway.oauthCount == 1)
        #expect(harness.gateway.signInCount == 0)
        #expect(harness.session.oauthProvider == .google)

        await gate.open()
        await taps.value
        await first.value
        #expect(harness.session.screen == .locked)
        #expect(harness.gateway.oauthCount == 1)
    }

    @Test func aPasswordSignInRunningOnTheSignInScreenBlocksOAuth() async {
        // The password sign-in is held on the wire, so the screen is still sign-in and
        // only `isWorking` stands in the way.
        let harness = harness(["migrated"], oauth: "migrated")
        let gate = Gate()
        harness.gateway.gateInSignIn = gate
        await harness.session.start()
        let signIn = Task { await harness.session.signIn(email: harness.account("migrated").email, password: VaultVectors.Account.password) }
        await gate.untilArrived()
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.isWorking)

        await harness.session.signIn(with: .google)
        await harness.session.signIn(with: .github)
        #expect(harness.gateway.oauthCount == 0)
        #expect(harness.session.oauthProvider == nil)

        await gate.open()
        await signIn.value
        #expect(harness.session.screen == .locked)
        #expect(harness.gateway.oauthCount == 0)
    }

    @Test func anOAuthFlowRunningOnTheSignInScreenBlocksAPasswordSignIn() async {
        let harness = harness(["migrated"], oauth: "migrated")
        let gate = Gate()
        harness.gateway.gateInOAuth = gate
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .github) }
        await gate.untilArrived()
        #expect(harness.session.screen == .signIn)

        await harness.session.signIn(email: harness.account("migrated").email, password: VaultVectors.Account.password)
        #expect(harness.gateway.signInCount == 0)
        #expect(harness.session.oauthProvider == .github)

        await gate.open()
        await flow.value
        #expect(harness.session.screen == .locked)
        #expect(harness.gateway.signInCount == 0)
    }

    // MARK: Not from other screens

    @Test func noFlowStartsFromTheUnlockScreenOrWhileUnlocked() async {
        let harness = harness(["migrated", "migrated-other-user"], oauth: "migrated-other-user")
        await harness.signIn("migrated")
        await harness.session.signIn(with: .google)
        #expect(harness.gateway.oauthCount == 0)
        #expect(harness.session.user?.id == harness.stores["migrated"]?.userId)

        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        let keys = harness.session.keyHolder.keys.map(hex)
        await harness.session.signIn(with: .github)
        #expect(harness.gateway.oauthCount == 0)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.user?.id == harness.stores["migrated"]?.userId)
        #expect(harness.session.keyHolder.keys.map(hex) == keys)
    }

    @Test func noFlowStartsBeforeLaunchFinishesOrWithNoConfiguration() async {
        let harness = harness(["migrated"], oauth: "migrated")
        // `.starting`: launch has not run.
        await harness.session.signIn(with: .google)
        #expect(harness.gateway.oauthCount == 0)

        let unconfigured = AppSession(gateway: nil)
        await unconfigured.signIn(with: .google)
        #expect(unconfigured.screen == .notConfigured)
    }

    // MARK: URLs from outside

    @Test(arguments: [
        "com.yidhan.app://auth-callback?code=\(fakeCode)",
        "com.yidhan.app://auth-callback?error=access_denied",
        "com.yidhan.app://auth-callback-evil?code=\(fakeCode)",
        "https://yidhan.vercel.app/?code=\(fakeCode)",
    ])
    func aURLOpenedFromOutsideChangesNothingOnAnyScreen(_ text: String) async throws {
        let url = try #require(URL(string: text))
        let harness = harness(["migrated"], oauth: "migrated")

        harness.session.handleOpenURL(url)
        #expect(harness.session.screen == .starting)
        await harness.session.start()
        harness.session.handleOpenURL(url)
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)

        await harness.signIn("migrated")
        harness.session.handleOpenURL(url)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)

        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        let keys = harness.session.keyHolder.keys.map(hex)
        harness.session.handleOpenURL(url)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys.map(hex) == keys)
        #expect(harness.session.user?.id == harness.stores["migrated"]?.userId)

        #expect(harness.gateway.oauthCount == 0)
        #expect(harness.gateway.signInCount == 1)
        #expect(harness.gateway.signOutCount == 0)
        #expect(harness.gateway.oauthCancelCount == 0)
    }

    @Test func aURLOpenedFromOutsideWhileTheSheetIsUpIsNotTheResult() async {
        let harness = harness(["migrated", "migrated-other-user"], oauth: "migrated")
        let gate = Gate()
        harness.gateway.gateInOAuth = gate
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()

        harness.session.handleOpenURL(URL(string: "com.yidhan.app://auth-callback?code=\(fakeCode)")!)
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.oauthProvider == .google)
        #expect(harness.gateway.oauthCancelCount == 0)

        await gate.open()
        await flow.value
        // The sheet's own result, not the outside URL, decided who signed in.
        #expect(harness.session.user?.id == harness.stores["migrated"]?.userId)
    }

    // MARK: Late results

    @Test func aSignOutWhileTheSheetIsUpDropsTheLateResultAndEndsTheFlow() async {
        let harness = harness(["migrated"], oauth: "migrated")
        let gate = Gate()
        harness.gateway.gateInOAuth = gate
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()

        await harness.session.signOut()
        #expect(harness.gateway.oauthCancelCount == 1)
        #expect(harness.session.oauthProvider == nil)
        #expect(harness.session.isWorking == false)

        await gate.open()
        await flow.value
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.signInError == nil)
        #expect(harness.gateway.readCount == 0)
    }

    @Test func aFlowStartedAfterTheSignOutIsNotEndedByIt() async {
        // The cancel belongs to the flow that was running, not to the next one.
        let harness = harness(["migrated"], oauth: "migrated")
        let gate = Gate()
        harness.gateway.gateInOAuth = gate
        await harness.session.start()
        let first = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()
        await harness.session.signOut()
        #expect(harness.gateway.oauthCancelCount == 1)

        await gate.open()
        await first.value
        harness.gateway.gateInOAuth = nil
        await harness.session.signIn(with: .github)
        #expect(harness.session.screen == .locked)
        #expect(harness.gateway.oauthCancelCount == 1)
    }

    @Test func aLockOrAutoLockWhileTheSheetIsUpHasNothingToLock() async {
        // The sheet only opens from the sign-in screen, where nothing is unlocked, so a
        // lock and an auto-lock do nothing there and the sign-in still lands locked.
        let harness = harness(["migrated"], oauth: "migrated")
        let gate = Gate()
        harness.gateway.gateInOAuth = gate
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()

        harness.session.lock()
        harness.session.didEnterBackground()
        harness.clock.advance(by: .seconds(2 * 60 * 60))
        harness.session.didBecomeActive()
        #expect(harness.session.screen == .signIn)
        #expect(harness.gateway.oauthCancelCount == 0)

        await gate.open()
        await flow.value
        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
    }

    // MARK: Account switch

    @Test func aSecondUserCarriesNothingAcrossFromTheFirst() async {
        let harness = harness(["migrated", "migrated-other-user"], oauth: "migrated")
        await harness.session.start()
        await harness.session.signIn(with: .google)
        await harness.session.unlock(passphrase: harness.account("migrated").rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        await harness.session.signOut()

        harness.gateway.oauthAccounts = [.google: harness.account("migrated-other-user").email, .github: harness.account("migrated-other-user").email]
        await harness.session.signIn(with: .github)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.user?.id == harness.stores["migrated-other-user"]?.userId)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.library.notes.isEmpty)
        #expect(harness.gateway.allWrites.isEmpty)
    }

    @Test func theFirstUsersLockoutDoesNotFollowTheSecond() async {
        let harness = harness(["migrated", "migrated-other-user"], oauth: "migrated")
        await harness.session.start()
        await harness.session.signIn(with: .google)
        for _ in 1...UnlockCopy.maxFailedAttempts {
            await harness.session.unlock(passphrase: harness.account("migrated").wrongPassphrase)
        }
        #expect(harness.session.lockoutSecondsRemaining != nil)
        await harness.session.signOut()

        harness.gateway.oauthAccounts = [.google: harness.account("migrated-other-user").email]
        await harness.session.signIn(with: .google)
        #expect(harness.session.lockoutSecondsRemaining == nil)
        #expect(harness.session.unlockNotice == nil)
        // The form is open for the second user: an attempt is weighed, not refused.
        await harness.session.unlock(passphrase: "not the passphrase at all")
        #expect(harness.session.unlockNotice != .lockedOut)
    }
}

@MainActor
@Suite("OAuth sign-in: Face ID", .serialized)
struct OAuthSignInBiometricTests {
    @Test func anOAuthSignInNeverOffersAnotherUsersFaceIDItem() async {
        let harness = BiometricHarness(accounts: ["migrated", "migrated-other-user"])
        await harness.enrolAndAutoLock("migrated")
        #expect(harness.keychain.item(for: harness.userId("migrated")) != nil)
        // The sign-out's delete fails, so the first user's item is still there.
        harness.keychain.deleteFails = true
        await harness.session.signOut()
        #expect(harness.keychain.item(for: harness.userId("migrated")) != nil)

        harness.gateway.oauthAccounts = [.google: harness.base.account("migrated-other-user").email]
        await harness.session.signIn(with: .google)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.user?.id == harness.userId("migrated-other-user"))
        #expect(harness.session.biometricOffer == nil)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.keychain.readCount == 0)
    }

    @Test func anOAuthSignInStoresNoKey() async {
        let harness = BiometricHarness(accounts: ["migrated"])
        harness.gateway.oauthAccounts = [.github: harness.base.account("migrated").email]
        await harness.session.start()
        await harness.session.signIn(with: .github)
        await harness.session.biometricWorkFinished()
        #expect(harness.keychain.storeCalls.isEmpty)
        #expect(harness.keychain.itemCount == 0)
        #expect(harness.session.keyHolder.isEmpty)
    }
}
