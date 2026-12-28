import CryptoKit
import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// 169-2: Google and GitHub sign-in through the real supabase-swift client, against the
// recording client. The browser sheet is `FakeWebSession`: it reads the authorize URL,
// plays the provider and the auth server's redirect, and returns the callback URL, an
// error or a cancel. No request reaches a real server or a provider's page. Every code,
// token and id here is fake.

/// Holds the fake sheet open until the test lets it finish.
actor SheetGate {
    private var isOpen = false
    private var arrived = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        arrived = true
        watchers.forEach { $0.resume() }
        watchers = []
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func untilArrived() async {
        guard !arrived else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// The browser sheet, in memory.
@MainActor
final class FakeWebSession: WebAuthenticationSession {
    enum Behaviour {
        /// The provider signs `email` in; the auth server redirects to the authorize URL's
        /// `redirect_to` with a new code bound to its `code_challenge`.
        case signIn(email: String)
        /// The sheet ends on this URL, whatever was asked.
        case returnURL(URL)
        /// The sheet ends on the auth callback with this query, as the auth server would
        /// send after the provider: `redirect_to` plus `?<query>`.
        case redirectWith(query: String)
        case fail(any Error)
        case cancel
    }

    let server: FakeSupabaseServer
    var behaviour: Behaviour
    /// When set, the sheet stays up until the test opens it.
    var gate: SheetGate?
    /// False: a cancel from code is ignored and the sheet still ends with its result
    /// later, as a late result would.
    var honoursCancel = true
    private(set) var authorizeURLs: [URL] = []
    private(set) var callbackSchemes: [String] = []
    private(set) var returnedURLs: [URL] = []
    private(set) var cancelCount = 0
    private var cancelledSinceStart = false

    init(server: FakeSupabaseServer, behaviour: Behaviour) {
        self.server = server
        self.behaviour = behaviour
    }

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        authorizeURLs.append(url)
        callbackSchemes.append(callbackScheme)
        cancelledSinceStart = false
        if let gate { await gate.pass() }
        if cancelledSinceStart, honoursCancel { throw WebAuthenticationError.cancelled }

        let query = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { first, _ in first })
        let result: URL
        switch behaviour {
        case .signIn(let email):
            let code = server.issueOAuthCode(for: email, challenge: query["code_challenge"] ?? "")
            result = URL(string: "\(query["redirect_to"] ?? "")?code=\(code)")!
        case .returnURL(let url):
            result = url
        case .redirectWith(let extra):
            result = URL(string: "\(query["redirect_to"] ?? "")?\(extra)")!
        case .fail(let error):
            throw error
        case .cancel:
            throw WebAuthenticationError.cancelled
        }
        returnedURLs.append(result)
        return result
    }

    func cancel() {
        cancelCount += 1
        cancelledSinceStart = true
    }
}

/// One recorder, one storage, one gateway with a fake sheet, one session.
@MainActor
struct OAuthHarness {
    let recorder: Recorder
    let storage = InMemoryAuthStorage()
    let web: FakeWebSession
    let gateway: SupabaseAuthGateway
    let session: AppSession

    init(accounts: [String], signIn name: String, policy: any RequestPolicy = ReadOnlyPolicy()) {
        recorder = Recorder(policy: policy)
        for account in accounts { recorder.server.add(VectorAccounts.named(account)) }
        web = FakeWebSession(server: recorder.server, behaviour: .signIn(email: VectorAccounts.named(name).email))
        gateway = recorder.gateway(storage: storage, webSession: web)
        session = AppSession(gateway: gateway)
    }

    var hasStoredSession: Bool { storage.snapshot.keys.contains(SupabaseAuthGateway.authStorageKey(for: recorder.configuration)) }
    var hasVerifier: Bool { storage.snapshot.keys.contains(gateway.codeVerifierKey) }
}

private func query(_ url: URL) -> [String: String] {
    Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { first, _ in first })
}

@MainActor
@Suite("Recording client: Google and GitHub sign-in")
struct OAuthRecordingTests {
    // MARK: The request list

    @Test(arguments: OAuthProvider.allCases)
    func aSignInSendsOneExchangeThenTheSetupReadAndNothingElse(provider: OAuthProvider) async throws {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        await harness.session.start()
        await harness.session.signIn(with: provider)

        #expect(harness.session.screen == .locked)
        #expect(harness.session.user?.id.value == VectorAccounts.named("migrated").userId)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.signInError == nil)
        #expect(harness.recorder.violations.isEmpty, "\(harness.recorder.violations)")

        // The authorize URL opens in the sheet; no request goes out for it.
        let authorize = try #require(harness.web.authorizeURLs.only)
        let parts = try #require(URLComponents(url: authorize, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "https")
        #expect(parts.host == harness.recorder.host)
        #expect(parts.path == "/auth/v1/authorize")
        let items = query(authorize)
        #expect(Set(items.keys) == ["provider", "redirect_to", "code_challenge", "code_challenge_method"])
        #expect(items["provider"] == provider.rawValue)
        #expect(items["redirect_to"] == "com.yidhan.app://auth-callback")
        #expect(items["code_challenge_method"] == "s256")
        let challenge = try #require(items["code_challenge"])
        #expect(challenge.count == 43, "base64url of a SHA-256, no padding")
        #expect(harness.web.callbackSchemes == ["com.yidhan.app"])
        // No key, secret or token rides in the URL.
        for secretish in ["fake-anon-key", "apikey", "secret", "client_id", "token", "verifier"] {
            #expect(!authorize.absoluteString.contains(secretish), "\(secretish)")
        }

        // Then the one exchange, then the read a sign-in already does.
        #expect(harness.recorder.requests.map(\.description) == [
            "POST /auth/v1/token?grant_type=pkce",
            "GET vault",
        ])
        let exchange = harness.recorder.requests[0]
        let parsed = try JSONSerialization.jsonObject(with: exchange.body)
        let body = try #require(parsed as? [String: String])
        #expect(Set(body.keys) == ["auth_code", "code_verifier"])
        let returned = try #require(harness.web.returnedURLs.only)
        let code = try #require(query(returned)["code"])
        #expect(body["auth_code"] == code)
        #expect(FakeSupabaseServer.s256(try #require(body["code_verifier"])) == challenge)
        // The verifier is used up; the session is stored for the next launch.
        #expect(!harness.hasVerifier)
        #expect(harness.hasStoredSession)
    }

    @Test func anAccountWithNoVaultSeesSetupAndSendsNoWrite() async {
        let harness = OAuthHarness(accounts: ["no-salt"], signIn: "no-salt")
        await harness.session.start()
        await harness.session.signIn(with: .github)
        // 169-5: set up on the phone, as a password account is.
        #expect(harness.session.screen == .setUp)
        #expect(harness.recorder.violations.isEmpty, "\(harness.recorder.violations)")
        #expect(harness.recorder.requests.map(\.description) == [
            "POST /auth/v1/token?grant_type=pkce",
            "GET vault",
            "GET /auth/v1/user",
            "GET /rest/v1/schema_version?select=min_ios_version",
        ])
    }

    @Test func signInUnlockLockAndSignOutWriteNothing() async {
        let account = VectorAccounts.named("migrated")
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        await harness.session.start()
        await harness.session.signIn(with: .google)
        await harness.session.unlock(passphrase: account.rightPassphrase)
        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.keyHolder.keys.map(hex) == account.masterKeyHex)
        await harness.session.followUpsFinished()
        harness.session.lock()
        await harness.session.signOut()
        #expect(!harness.hasStoredSession)
        #expect(harness.recorder.violations.isEmpty, "\(harness.recorder.violations)")
        #expect(harness.recorder.requests.allSatisfy { ["GET", "POST"].contains($0.method) })
        #expect(harness.recorder.requests.filter { $0.method == "POST" }.map(\.description) == [
            "POST /auth/v1/token?grant_type=pkce",
            "POST /auth/v1/logout?scope=global",
        ])
    }

    @Test func theVerifierKeyIsTheOneSupabaseSwiftUses() async throws {
        // `codeVerifierKey` names supabase-swift's private storage key. If a new version
        // renames it, this fails, and so would every cleanup that relies on it.
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        let gate = SheetGate()
        harness.web.gate = gate
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()

        let stored = try #require(harness.storage.snapshot[harness.gateway.codeVerifierKey])
        let authorize = try #require(harness.web.authorizeURLs.only)
        let challenge = try #require(query(authorize)["code_challenge"])
        #expect(FakeSupabaseServer.s256(String(decoding: stored, as: UTF8.self)) == challenge)
        #expect(harness.storage.snapshot.count == 1, "only the verifier, no session yet")

        await gate.open()
        await flow.value
        #expect(!harness.hasVerifier)
    }

    // MARK: Cancel and errors send nothing

    @Test func aCancelSendsNothingSaysNothingAndLeavesNoVerifier() async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        harness.web.behaviour = .cancel
        await harness.session.start()
        await harness.session.signIn(with: .google)

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.signInError == nil)
        #expect(harness.recorder.requests.isEmpty)
        #expect(harness.storage.isEmpty)
    }

    @Test(arguments: [
        "com.yidhan.app2://auth-callback?code=CODE",
        "com.yidhan.app://auth-callback-evil?code=CODE",
        "com.yidhan.app://auth-callback.example.test?code=CODE",
        "com.yidhan.app://auth-callback/more?code=CODE",
        "com.yidhan.app://auth-callback:8443?code=CODE",
        "com.yidhan.app:auth-callback?code=CODE",
        "https://yidhan.vercel.app/?code=CODE",
    ])
    func aSheetThatEndsOnAnotherURLSendsNothing(_ template: String) async throws {
        let account = VectorAccounts.named("migrated")
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        await harness.session.start()
        // A real code, issued for the flow's own challenge, on the wrong URL.
        harness.web.behaviour = .signIn(email: account.email)
        let gate = SheetGate()
        harness.web.gate = gate
        let flow = Task { await harness.session.signIn(with: .github) }
        await gate.untilArrived()
        let authorize = try #require(harness.web.authorizeURLs.only)
        let challenge = query(authorize)["code_challenge"] ?? ""
        let code = harness.recorder.server.issueOAuthCode(for: account.email, challenge: challenge)
        harness.web.behaviour = .returnURL(try #require(URL(string: template.replacingOccurrences(of: "CODE", with: code))))
        await gate.open()
        await flow.value

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.session.signInError == SignInErrorText.generic)
        #expect(harness.recorder.requests.isEmpty)
        #expect(harness.storage.isEmpty)
        #expect(harness.session.signInError?.contains(code) == false)
    }

    @Test(arguments: [
        "error=access_denied&error_description=The+user+denied+access",
        "error=server_error&error_code=unexpected_failure&error_description=Unverified+email+with+github",
        "code=0b5f8e2c-1d3a-4c6e-9f70-2a4b6c8d0e1f&error=server_error",
        "",
        "code=",
        "state=nothing",
    ])
    func aCallbackWithAnErrorOrNoCodeSendsNothingButTheMessage(_ extra: String) async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        harness.web.behaviour = .redirectWith(query: extra)
        await harness.session.start()
        await harness.session.signIn(with: .google)

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.signInError == SignInErrorText.generic)
        #expect(harness.recorder.requests.isEmpty)
        #expect(harness.storage.isEmpty)
        // The provider's own words never reach the screen.
        #expect(harness.session.signInError?.contains("github") == false)
        #expect(harness.session.signInError?.contains("denied") == false)
    }

    @Test func aSheetThatFailsSendsNothing() async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        harness.web.behaviour = .fail(WebAuthenticationError.failed)
        await harness.session.start()
        await harness.session.signIn(with: .github)
        #expect(harness.session.signInError == SignInErrorText.generic)
        #expect(harness.recorder.requests.isEmpty)
        #expect(harness.storage.isEmpty)
    }

    @Test func aCodeTheServerRefusesShowsTheGenericLineAndLeavesNoVerifier() async throws {
        // The code was issued for another flow's challenge: the server refuses it.
        let account = VectorAccounts.named("migrated")
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        let code = harness.recorder.server.issueOAuthCode(for: account.email, challenge: "not-this-flows-challenge")
        harness.web.behaviour = .redirectWith(query: "code=\(code)")
        await harness.session.start()
        await harness.session.signIn(with: .google)

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.signInError == SignInErrorText.generic)
        #expect(harness.recorder.requests.map(\.description) == ["POST /auth/v1/token?grant_type=pkce"])
        #expect(harness.storage.isEmpty)
    }

    @Test func noConnectionAtTheExchangeShowsTheWebsLine() async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        // Every request fails as if offline: no recorder answers this host.
        let offline = SupabaseAuthGateway(
            configuration: SupabaseConfiguration(host: "offline-\(UUID().uuidString.prefix(6).lowercased()).example.test", anonKey: "fake-anon-key")!,
            urlSession: harness.recorder.urlSession(),
            storage: InMemoryAuthStorage(),
            webSession: harness.web
        )
        let session = AppSession(gateway: offline)
        await session.start()
        harness.web.behaviour = .redirectWith(query: "code=0b5f8e2c-1d3a-4c6e-9f70-2a4b6c8d0e1f")
        await session.signIn(with: .google)
        #expect(session.signInError == SignInErrorText.network)
        #expect(session.screen == .signIn)
    }

    @Test func aBackendWithNoSheetRefusesBeforeAnyRequest() async {
        let recorder = Recorder()
        let storage = InMemoryAuthStorage()
        let gateway = recorder.gateway(storage: storage)
        await #expect(throws: OAuthSignInError.notOffered) {
            _ = try await gateway.signIn(with: .google)
        }
        #expect(recorder.requests.isEmpty)
        #expect(storage.isEmpty)
    }

    // MARK: Once

    @Test func aSecondCallWhileTheSheetIsUpOpensNoSecondSheet() async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        let gate = SheetGate()
        harness.web.gate = gate
        let first = Task { try await harness.gateway.signIn(with: .google) }
        await gate.untilArrived()

        await #expect(throws: OAuthSignInError.alreadyRunning) {
            _ = try await harness.gateway.signIn(with: .github)
        }
        #expect(harness.web.authorizeURLs.count == 1)

        await gate.open()
        _ = try? await first.value
        #expect(harness.recorder.requests.map(\.description) == ["POST /auth/v1/token?grant_type=pkce"])
    }

    @Test func theSameCodeIsNeverExchangedTwice() async throws {
        let account = VectorAccounts.named("migrated")
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        await harness.session.start()
        await harness.session.signIn(with: .google)
        #expect(harness.session.screen == .locked)
        let first = try #require(harness.web.returnedURLs.only)
        await harness.session.signOut()
        let before = harness.recorder.requests.count

        // A second flow whose sheet ends on the first flow's callback, code and all.
        harness.web.behaviour = .returnURL(first)
        await harness.session.signIn(with: .google)
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.signInError == SignInErrorText.generic)
        #expect(harness.recorder.requests.count == before, "no second exchange")
        #expect(!harness.hasVerifier)
        #expect(!harness.hasStoredSession)

        // A fresh flow still works.
        harness.web.behaviour = .signIn(email: account.email)
        await harness.session.signIn(with: .google)
        #expect(harness.session.screen == .locked)
    }

    @Test func aFinishedFlowsCodeSentDirectlyToTheGatewayAgainIsRefused() async throws {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        _ = try await harness.gateway.signIn(with: .github)
        let first = try #require(harness.web.returnedURLs.only)
        await harness.gateway.signOut()
        let before = harness.recorder.requests.count
        harness.web.behaviour = .returnURL(first)
        await #expect(throws: OAuthSignInError.codeAlreadyUsed) {
            _ = try await harness.gateway.signIn(with: .github)
        }
        #expect(harness.recorder.requests.count == before)
    }

    // MARK: Late results

    @Test func aSignOutWhileTheSheetIsUpClosesItAndSendsNothing() async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        let gate = SheetGate()
        harness.web.gate = gate
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()

        await harness.session.signOut()
        #expect(harness.web.cancelCount == 1)
        await gate.open()
        await flow.value

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.recorder.requests.isEmpty)
        #expect(harness.storage.isEmpty)
    }

    @Test func aSheetThatIgnoresTheCancelAndReturnsACodeLateSendsNothing() async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        let gate = SheetGate()
        harness.web.gate = gate
        harness.web.honoursCancel = false
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await gate.untilArrived()

        await harness.session.signOut()
        await gate.open()
        await flow.value

        #expect(harness.web.returnedURLs.count == 1, "the sheet did return a code")
        #expect(harness.session.screen == .signIn)
        #expect(harness.recorder.requests.isEmpty)
        #expect(harness.storage.isEmpty)
    }

    @Test func aSignOutDuringTheExchangeRemovesTheLateSession() async {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        let held = HeldReply()
        harness.recorder.server.holdNextCodeExchange(held)
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await held.untilArrived()

        await harness.session.signOut()
        held.open()
        await flow.value

        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(!harness.hasStoredSession, "the session the late exchange stored is gone")
        #expect(harness.gateway.client.auth.currentSession == nil)
        // The exchange, then the end of the session it made. No user read.
        #expect(harness.recorder.requests.map(\.description) == [
            "POST /auth/v1/token?grant_type=pkce",
            "POST /auth/v1/logout?scope=local",
        ])
        #expect(harness.recorder.violations.isEmpty, "\(harness.recorder.violations)")
    }

    @Test func aPasswordSignInAfterTheCancelWaitsForTheLateExchangeAndKeepsItsSession() async throws {
        // A sign-out during the exchange, then another user signs in at once. The late
        // session must not land over theirs.
        let first = VectorAccounts.named("migrated")
        let second = VectorAccounts.named("migrated-other-user")
        let harness = OAuthHarness(accounts: ["migrated", "migrated-other-user"], signIn: "migrated")
        let held = HeldReply()
        harness.recorder.server.holdNextCodeExchange(held)
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await held.untilArrived()

        await harness.session.signOut()
        let password = Task { await harness.session.signIn(email: second.email, password: VectorAccounts.password) }
        // The password sign-in waits for the late exchange: nothing of it is sent yet.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!harness.recorder.requests.contains { $0.query["grant_type"] == "password" })

        held.open()
        await flow.value
        await password.value

        #expect(harness.session.screen == .locked)
        #expect(harness.session.user?.id.value == second.userId)
        let current = harness.gateway.client.auth.currentSession?.user.id.uuidString.lowercased()
        #expect(current == second.userId)
        #expect(current != first.userId)
        #expect(harness.recorder.requests.map(\.description) == [
            "POST /auth/v1/token?grant_type=pkce",
            "POST /auth/v1/logout?scope=local",
            "POST /auth/v1/token?grant_type=password",
            "GET vault",
        ])
    }

    @Test func aNewFlowAfterTheCancelWaitsForTheLateExchange() async throws {
        let second = VectorAccounts.named("migrated-other-user")
        let harness = OAuthHarness(accounts: ["migrated", "migrated-other-user"], signIn: "migrated")
        let held = HeldReply()
        harness.recorder.server.holdNextCodeExchange(held)
        await harness.session.start()
        let flow = Task { await harness.session.signIn(with: .google) }
        await held.untilArrived()

        await harness.session.signOut()
        harness.web.behaviour = .signIn(email: second.email)
        let next = Task { await harness.session.signIn(with: .github) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.web.authorizeURLs.count == 1, "the second sheet waits")

        held.open()
        await flow.value
        await next.value
        #expect(harness.session.user?.id.value == second.userId)
        #expect(harness.gateway.client.auth.currentSession?.user.id.uuidString.lowercased() == second.userId)
    }

    @Test func aCancelWhileAFlowWaitsToBeginEndsItBeforeAnySheet() async {
        // Flow A is cancelled mid-exchange. Flow B starts and waits for A to unwind. A
        // second cancel must end B too: it never opens a sheet or stores a session.
        let second = VectorAccounts.named("migrated-other-user")
        let harness = OAuthHarness(accounts: ["migrated", "migrated-other-user"], signIn: "migrated")
        let held = HeldReply()
        harness.recorder.server.holdNextCodeExchange(held)
        await harness.session.start()
        let flowA = Task { await harness.session.signIn(with: .google) }
        await held.untilArrived()
        await harness.session.signOut()

        harness.web.behaviour = .signIn(email: second.email)
        let flowB = Task { await harness.session.signIn(with: .github) }
        // B is waiting in the gateway: A still runs. Not a fixed time: on a busy machine B
        // had not reached the gateway yet, and the cancel below came too early for it.
        for _ in 0..<1_000 where !harness.gateway.oauthFlows.hasWaitingFlow {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.gateway.oauthFlows.hasWaitingFlow)
        #expect(harness.web.authorizeURLs.count == 1)
        await harness.session.signOut()

        held.open()
        await flowA.value
        await flowB.value

        #expect(harness.web.authorizeURLs.count == 1, "B opened no sheet")
        #expect(harness.session.screen == .signIn)
        #expect(harness.session.user == nil)
        #expect(!harness.hasStoredSession)
        #expect(harness.gateway.client.auth.currentSession == nil)
        #expect(harness.recorder.requests.filter { $0.query["grant_type"] == "pkce" }.count == 1, "only A's exchange")
    }

    @Test func aCancelBetweenTheAuthorizeURLAndTheSheetOpensNoSheet() async throws {
        let account = VectorAccounts.named("migrated")
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        let gateway = harness.gateway
        gateway.beforeSheet = { await gateway.cancelOAuthSignIn() }

        await #expect(throws: OAuthSignInError.interrupted) {
            _ = try await gateway.signIn(with: .google)
        }
        #expect(harness.web.authorizeURLs.isEmpty, "no sheet for a cancelled flow")
        #expect(!harness.hasVerifier)
        #expect(harness.recorder.requests.isEmpty)

        // Nothing is left running: a password sign-in goes straight through.
        gateway.beforeSheet = nil
        let user = try await gateway.signIn(email: account.email, password: VectorAccounts.password)
        #expect(user.id.value == account.userId)
    }

    @Test func aVerifierLeftByAnUnfinishedFlowIsRemovedAtLaunch() async throws {
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        try harness.storage.store(key: harness.gateway.codeVerifierKey, value: Data("left-by-a-crash".utf8))
        #expect(try await harness.gateway.restoreSession() == nil)
        #expect(!harness.hasVerifier)
        #expect(harness.recorder.requests.isEmpty)
    }

    @Test func aVerifierLeftByAnUnfinishedFlowIsRemovedAtSignOut() async throws {
        let account = VectorAccounts.named("migrated")
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        _ = try await harness.gateway.signIn(email: account.email, password: VectorAccounts.password)
        try harness.storage.store(key: harness.gateway.codeVerifierKey, value: Data("left-by-a-crash".utf8))
        await harness.gateway.signOut()
        #expect(!harness.hasVerifier)
        #expect(harness.storage.isEmpty)
    }

    // MARK: Signed in already

    @Test func aCallbackWhileUnlockedAsAnotherUserReplacesNothing() async throws {
        let first = VectorAccounts.named("migrated")
        let second = VectorAccounts.named("migrated-other-user")
        let harness = OAuthHarness(accounts: ["migrated", "migrated-other-user"], signIn: "migrated-other-user")
        await harness.session.start()
        await harness.session.signIn(email: first.email, password: VectorAccounts.password)
        await harness.session.unlock(passphrase: first.rightPassphrase)
        await harness.session.followUpsFinished()
        #expect(harness.session.screen == .unlocked)
        let keys = harness.session.keyHolder.keys.map(hex)
        let stored = harness.storage.snapshot
        let before = harness.recorder.requests.count

        // A real code for the second user arrives from outside, then the sign-in is tried.
        let code = harness.recorder.server.issueOAuthCode(for: second.email, challenge: "any")
        harness.session.handleOpenURL(try #require(URL(string: "com.yidhan.app://auth-callback?code=\(code)")))
        await harness.session.signIn(with: .github)

        #expect(harness.session.screen == .unlocked)
        #expect(harness.session.user?.id.value == first.userId)
        #expect(harness.session.keyHolder.keys.map(hex) == keys)
        #expect(harness.storage.snapshot == stored)
        #expect(harness.web.authorizeURLs.isEmpty)
        #expect(harness.recorder.requests.count == before)
    }

    @Test func aCallbackWhileLockedUnlocksNothing() async throws {
        let account = VectorAccounts.named("migrated")
        let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
        await harness.session.start()
        await harness.session.signIn(email: account.email, password: VectorAccounts.password)
        #expect(harness.session.screen == .locked)
        let before = harness.recorder.requests.count

        let code = harness.recorder.server.issueOAuthCode(for: account.email, challenge: "any")
        harness.session.handleOpenURL(try #require(URL(string: "com.yidhan.app://auth-callback?code=\(code)")))
        await harness.session.signIn(with: .google)

        #expect(harness.session.screen == .locked)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.recorder.requests.count == before)
        #expect(harness.web.authorizeURLs.isEmpty)
    }

    // MARK: Account switch

    @Test func aSecondOAuthUserCarriesNothingAcross() async {
        let first = VectorAccounts.named("migrated")
        let second = VectorAccounts.named("migrated-other-user")
        let harness = OAuthHarness(accounts: ["migrated", "migrated-other-user"], signIn: "migrated")
        await harness.session.start()
        await harness.session.signIn(with: .google)
        await harness.session.unlock(passphrase: first.rightPassphrase)
        await harness.session.followUpsFinished()
        #expect(harness.session.screen == .unlocked)
        await harness.session.signOut()

        harness.web.behaviour = .signIn(email: second.email)
        await harness.session.signIn(with: .github)
        #expect(harness.session.screen == .locked)
        #expect(harness.session.user?.id.value == second.userId)
        #expect(harness.session.keyHolder.isEmpty)
        #expect(harness.session.library.notes.isEmpty)
        #expect(harness.gateway.client.auth.currentSession?.user.id.uuidString.lowercased() == second.userId)
        #expect(harness.recorder.violations.isEmpty, "\(harness.recorder.violations)")
    }

    // MARK: Nothing leaks

    @Test func noCodeURLOrTokenAppearsInAnErrorString() async throws {
        let account = VectorAccounts.named("migrated")
        var texts: [String] = []
        let cases: [FakeWebSession.Behaviour] = [
            .redirectWith(query: "error=server_error&error_description=leak-me"),
            .returnURL(URL(string: "com.yidhan.app://auth-callback-evil?code=0b5f8e2c-1d3a-4c6e-9f70-2a4b6c8d0e1f")!),
            .redirectWith(query: "code=0b5f8e2c-1d3a-4c6e-9f70-2a4b6c8d0e1f"),
            .fail(URLError(.badURL, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "com.yidhan.app://auth-callback?code=0b5f8e2c-1d3a-4c6e-9f70-2a4b6c8d0e1f")!])),
        ]
        for behaviour in cases {
            let harness = OAuthHarness(accounts: ["migrated"], signIn: "migrated")
            harness.web.behaviour = behaviour
            await harness.session.start()
            await harness.session.signIn(with: .google)
            texts.append(try #require(harness.session.signInError))
            // The gateway's own errors, too.
            harness.web.behaviour = behaviour
            do {
                _ = try await harness.gateway.signIn(with: .google)
            } catch {
                texts.append(String(describing: error))
                texts.append(error.localizedDescription)
            }
        }
        for text in texts {
            for leak in ["0b5f8e2c", "://", "leak-me", "code=", "token", account.email] {
                #expect(!text.contains(leak), "\(leak) in \(text)")
            }
        }
    }

    @Test func noOAuthCodePathLogsOrPrints() throws {
        // supabase-swift logs the callback URL through its logger; the app sets none.
        // And no file on the OAuth path prints or logs.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = [
            "Sources/YidhanSupabase/SupabaseAuthGateway.swift",
            "Sources/YidhanSupabase/SessionFactory.swift",
            "Sources/YidhanCore/Session/OAuthSignIn.swift",
            "Sources/YidhanCore/Session/SystemWebAuthenticationSession.swift",
            "Sources/YidhanCore/Session/AppSession.swift",
        ]
        for file in files {
            let text = try String(contentsOf: root.appending(path: file), encoding: .utf8)
            for banned in ["print(", "NSLog(", "os_log(", "Logger(", "logger:", "debugPrint(", "dump("] {
                #expect(!text.contains(banned), "\(banned) in \(file)")
            }
        }
    }
}

private extension Array {
    /// The one element, or nil when there are none or several.
    var only: Element? { count == 1 ? first : nil }
}
