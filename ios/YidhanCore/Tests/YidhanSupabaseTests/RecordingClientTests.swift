import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// Milestone 166, "Done when": a test with a recording Supabase client shows no insert,
// update, delete, RPC that writes, or updateUser call across sign-in, unlock and lock.
// Pull joins this in 166-2.

@MainActor
@Suite("Recording client: sign-in, unlock and lock write nothing")
struct RecordingClientTests {
    /// A migrated account, an unmigrated one, a v1 legacy key check, and broken vaults
    /// (a wrap that does not open; a vault object that does not parse).
    nonisolated static let accounts = [
        "migrated",
        "unmigrated",
        "unmigrated-v1-key-check",
        "damaged-wrap-valid-legacy",
        "malformed-vault-valid-legacy",
    ]

    @Test(arguments: accounts)
    func signInUnlockLockAndSignOutSendNoWrite(name: String) async {
        let account = VectorAccounts.named(name)
        let recorder = Recorder()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())

        await session.start()
        #expect(session.screen == .signIn)
        await session.signIn(email: account.email, password: VectorAccounts.password)
        #expect(session.screen == .locked)
        await session.unlock(passphrase: account.wrongPassphrase)
        #expect(session.screen == .locked)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        #expect(session.keyHolder.keys.map(hex) == account.masterKeyHex)
        session.lock()
        #expect(session.keyHolder.isEmpty)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        await session.signOut()
        #expect(session.keyHolder.isEmpty)

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        // Sign-in, the setup check, three unlock reads, logout. Nothing else.
        #expect(recorder.requests.map(\.description) == [
            "POST /auth/v1/token?grant_type=password",
            "GET /auth/v1/user",
            "GET /auth/v1/user",
            "GET /auth/v1/user",
            "GET /auth/v1/user",
            "POST /auth/v1/logout?scope=global",
        ])
    }

    @Test func theWebWouldHaveWrittenForTheV1KeyCheckAndThisDoesNot() {
        // The vector records the web's own unlock writing the key-check upgrade, so the
        // test above is not passing because there was nothing to write.
        #expect(VectorAccounts.named("unmigrated-v1-key-check").attempts.first { $0.result == "unlocked" }?.writes.count == 1)
    }

    @Test func fiveWrongPassphrasesSendNoWrite() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)

        for _ in 1...5 {
            await session.unlock(passphrase: account.wrongPassphrase)
            #expect(session.keyHolder.isEmpty)
        }
        #expect(session.lockoutSecondsRemaining != nil)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test(arguments: ["no-salt", "no-salt-with-vault"])
    func anAccountWithNoSaltSeesFinishSetupAndSendsNoWrite(name: String) async {
        let account = VectorAccounts.named(name)
        let recorder = Recorder()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)

        #expect(session.screen == .needsWebSetup)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.requests.map(\.description) == ["POST /auth/v1/token?grant_type=password", "GET /auth/v1/user"])
    }

    @Test func thePassphraseNeverLeavesTheDevice() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        await session.unlock(passphrase: account.wrongPassphrase)
        await session.unlock(passphrase: account.rightPassphrase)

        for request in recorder.requests {
            for secret in [account.rightPassphrase, account.wrongPassphrase] {
                #expect(!request.description.contains(secret))
                #expect(!request.bodyText.contains(secret))
                #expect(!request.headers.values.contains { $0.contains(secret) })
            }
        }
        // The password goes only in the body of the password sign-in.
        let carrying = recorder.requests.filter { $0.bodyText.contains(VectorAccounts.password) || $0.description.contains(VectorAccounts.password) }
        #expect(carrying.map(\.description) == ["POST /auth/v1/token?grant_type=password"])
    }
}

@MainActor
@Suite("Recording client: launch and sign-in failures")
struct RecordingClientLaunchTests {
    @Test func withNoConfigurationNoRequestIsMade() async {
        let recorder = Recorder()
        let session = SessionFactory.makeSession(infoDictionary: [:], urlSession: recorder.urlSession(), storage: InMemoryAuthStorage())
        #expect(session.screen == .notConfigured)
        await session.start()
        await session.signIn(email: "someone@example.invalid", password: VectorAccounts.password)
        await session.unlock(passphrase: "fake passphrase")
        await session.signOut()
        #expect(session.screen == .notConfigured)
        #expect(recorder.requests.isEmpty)
    }

    @Test(arguments: [
        [:],
        [SupabaseConfiguration.hostKey: "", SupabaseConfiguration.anonKeyKey: ""],
        [SupabaseConfiguration.hostKey: "abcd.supabase.co", SupabaseConfiguration.anonKeyKey: ""],
        [SupabaseConfiguration.hostKey: "", SupabaseConfiguration.anonKeyKey: "fake-anon-key"],
        [SupabaseConfiguration.hostKey: "$(YIDHAN_SUPABASE_HOST)", SupabaseConfiguration.anonKeyKey: "$(YIDHAN_SUPABASE_ANON_KEY)"],
        [SupabaseConfiguration.hostKey: "https://abcd.supabase.co", SupabaseConfiguration.anonKeyKey: "fake-anon-key"],
        [SupabaseConfiguration.hostKey: "abcd.supabase.co/path", SupabaseConfiguration.anonKeyKey: "fake-anon-key"],
        [SupabaseConfiguration.hostKey: "localhost", SupabaseConfiguration.anonKeyKey: "fake-anon-key"],
        [SupabaseConfiguration.hostKey: "YOUR_PROJECT_REF.supabase.co", SupabaseConfiguration.anonKeyKey: "YOUR_ANON_KEY"],
    ] as [[String: String]])
    func incompleteConfigurationIsNoConfiguration(info: [String: String]) {
        #expect(SupabaseConfiguration(infoDictionary: info) == nil)
    }

    @Test func aBareHostIsAConfiguration() {
        let configuration = SupabaseConfiguration(infoDictionary: [
            SupabaseConfiguration.hostKey: " abcd.supabase.co ",
            SupabaseConfiguration.anonKeyKey: "fake-anon-key",
        ])
        #expect(configuration?.url.absoluteString == "https://abcd.supabase.co")
    }

    @Test func aStoredSessionRestoresToTheUnlockScreen() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let storage = InMemoryAuthStorage()
        let first = AppSession(gateway: recorder.gateway(storage: storage))
        await first.start()
        await first.signIn(email: account.email, password: VectorAccounts.password)
        await first.unlock(passphrase: account.rightPassphrase)
        #expect(first.screen == .unlocked)

        // Relaunch: the sign-in survives, the keys do not.
        let relaunched = AppSession(gateway: recorder.gateway(storage: storage))
        await relaunched.start()
        #expect(relaunched.screen == .locked)
        #expect(relaunched.keyHolder.isEmpty)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func aRevokedSessionAtLaunchLandsOnSignIn() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let storage = InMemoryAuthStorage()
        let first = AppSession(gateway: recorder.gateway(storage: storage))
        await first.start()
        await first.signIn(email: account.email, password: VectorAccounts.password)
        #expect(!storage.isEmpty)

        recorder.server.revokeAll(userId: account.userId)
        let relaunched = AppSession(gateway: recorder.gateway(storage: storage))
        await relaunched.start()

        #expect(relaunched.screen == .signIn)
        #expect(relaunched.user == nil)
        #expect(relaunched.keyHolder.isEmpty)
        #expect(storage.isEmpty, "the refused session is cleared")
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func anExpiredSessionWhoseRefreshIsRefusedLandsOnSignIn() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        recorder.server.tokenLifetime = 5
        let storage = InMemoryAuthStorage()
        let first = AppSession(gateway: recorder.gateway(storage: storage))
        await first.start()
        await first.signIn(email: account.email, password: VectorAccounts.password)

        recorder.server.revokeAll(userId: account.userId)
        let relaunched = AppSession(gateway: recorder.gateway(storage: storage))
        await relaunched.start()

        #expect(relaunched.screen == .signIn)
        #expect(relaunched.keyHolder.isEmpty)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(recorder.requests.contains { $0.description == "POST /auth/v1/token?grant_type=refresh_token" })
    }

    @Test func wrongCredentialsShowTheWebsText() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: "not-the-password")
        #expect(session.screen == .signIn)
        #expect(session.signInError == "Invalid email or password")
    }

    @Test func noConnectionAtSignInShowsTheWebsText() async {
        let recorder = Recorder()
        recorder.server.failSignIn(with: .failure(URLError(.notConnectedToInternet)))
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: "someone@example.invalid", password: VectorAccounts.password)
        #expect(session.signInError == "Network error. Please check your connection")
    }

    @Test func rateLimitedSignInShowsTheWebsText() async {
        let recorder = Recorder()
        recorder.server.failSignIn(with: .json(status: 429, ["code": .string("over_request_rate_limit"), "message": .string("Request rate limit reached")]))
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: "someone@example.invalid", password: VectorAccounts.password)
        #expect(session.signInError == "Too many attempts. Please try again later")
    }

    @Test func unconfirmedEmailShowsTheWebsText() async {
        let recorder = Recorder()
        recorder.server.failSignIn(with: .json(status: 400, ["code": .string("email_not_confirmed"), "message": .string("Email not confirmed")]))
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: "someone@example.invalid", password: VectorAccounts.password)
        #expect(session.signInError == "Please confirm your email before signing in")
    }
}

/// The recorder itself: it must catch a write from the real client, or the tests above
/// prove nothing.
@MainActor
@Suite("Recording client: the recorder catches writes")
struct RecorderSelfTests {
    @Test func updateUserFromTheRealClientIsAViolation() async throws {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: VectorAccounts.password)

        _ = try? await gateway.client.auth.update(user: UserAttributes(data: ["vault": .null]))

        #expect(recorder.violations.count == 1)
        #expect(recorder.violations.first?.hasPrefix("updateUser") == true)
    }

    @Test func tableWritesAndRPCsFromTheRealClientAreViolations() async throws {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let gateway = recorder.gateway()
        _ = try await gateway.signIn(email: account.email, password: VectorAccounts.password)

        _ = try? await gateway.client.from("notes").insert(["id": "fake"]).execute()
        _ = try? await gateway.client.from("notes").update(["title": ""]).eq("id", value: "fake").execute()
        _ = try? await gateway.client.from("notes").delete().eq("id", value: "fake").execute()
        _ = try? await gateway.client.from("notes").upsert(["id": "fake"]).execute()
        _ = try? await gateway.client.rpc("delete_account").execute()

        #expect(recorder.violations.count == 5, "\(recorder.violations)")
    }

    @Test func readsAreAllowedSoPullsCanJoinIn166_2() {
        let policy = ReadOnlyPolicy()
        func request(_ method: String, _ path: String, _ query: [String: String] = [:]) -> RecordedRequest {
            RecordedRequest(method: method, path: path, query: query, headers: [:], body: Data())
        }
        #expect(policy.violation(request("GET", "/rest/v1/notes")) == nil)
        #expect(policy.violation(request("HEAD", "/rest/v1/notes")) == nil)
        #expect(policy.violation(request("POST", "/rest/v1/rpc/fetch_shared_note")) != nil)
        #expect(ReadOnlyPolicy(readOnlyRPCs: ["fetch_shared_note"]).violation(request("POST", "/rest/v1/rpc/fetch_shared_note")) == nil)
        #expect(policy.violation(request("POST", "/auth/v1/token", ["grant_type": "pkce"])) != nil)
        #expect(policy.violation(request("POST", "/auth/v1/signup")) != nil)
        #expect(policy.violation(request("POST", "/auth/v1/recover")) != nil)
        #expect(policy.violation(request("POST", "/functions/v1/delete-account")) != nil)
        #expect(policy.violation(request("POST", "/storage/v1/object/x")) != nil)
    }
}
