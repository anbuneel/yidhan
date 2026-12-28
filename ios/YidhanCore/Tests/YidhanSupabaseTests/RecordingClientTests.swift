import Foundation
import Supabase
import Testing
@testable import YidhanCore
@testable import YidhanSupabase

// Milestone 166, "Done when": a test with a recording Supabase client shows no insert,
// update, delete, RPC that writes, or updateUser call across sign-in, unlock, pull,
// refresh, lock and sign-out.
//
// From 169-1 a passphrase unlock may write: the migration of an account with no vault
// and the upgrade of a v1 key check. Those accounts moved to `FollowUpWriteTests`, which
// run under their own policy. The policy here is unchanged: every account below has a
// vault in some form and a current key check, so it must still send zero writes.

@MainActor
@Suite("Recording client: sign-in, unlock and lock write nothing")
struct RecordingClientTests {
    /// Nothing to migrate and a current key check: a migrated account, one with a
    /// recovery wrap, one whose recovery wrap this build cannot read, and broken or
    /// newer vaults (a wrap that does not open; a vault object that does not parse; a
    /// vault version this build does not know). None of them may be written to.
    nonisolated static let accounts = [
        "migrated",
        "migrated-with-recovery-wrap",
        "migrated-unsupported-recovery-wrap",
        "damaged-wrap-valid-legacy",
        "malformed-vault-valid-legacy",
        "unsupported-vault-valid-legacy",
    ]

    @Test(arguments: accounts)
    func signInUnlockLockAndSignOutSendNoWrite(name: String) async {
        let account = VectorAccounts.named(name)
        let recorder = Recorder()
        recorder.server.add(account)
        // Three notes, one in the trash past the web's 30 days: the web would delete it.
        let expired = PulledFixtures.noteRow(index: 3, account: account, keys: PulledFixtures.keys(account), deletedAt: "2020-01-01T00:00:00+00:00")
        PulledFixtures.seed(recorder.server, account: account, count: 2, extra: [expired])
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
        await session.followUpsFinished()
        await session.loadLibrary()
        #expect(session.library.notes.count == 2)
        await session.loadLibrary()
        #expect(session.library.notes.count == 2)
        session.lock()
        #expect(session.keyHolder.isEmpty)
        #expect(session.library.notes.isEmpty)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked)
        await session.followUpsFinished()
        await session.loadLibrary()
        #expect(session.library.notes.count == 2)
        await session.signOut()
        #expect(session.keyHolder.isEmpty)
        #expect(session.library.notes.isEmpty)

        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        // Sign-in, the setup check, two unlock reads, a pull and a refresh, the third
        // unlock read, a pull, logout. Nothing else.
        let pull = PulledFixtures.pull()
        // Each unlock that opened also asks about the marker for older apps. It is there, so
        // nothing is written.
        let askAboutMarker = "GET /auth/v1/user"
        #expect(recorder.requests.map(\.description) == [
            "POST /auth/v1/token?grant_type=password",
            "GET vault",
            "GET vault",
            "GET vault", askAboutMarker,
        ] + pull + pull + [
            "GET vault", askAboutMarker,
        ] + pull + [
            "POST /auth/v1/logout?scope=global",
        ])
        #expect(recorder.requests.allSatisfy { ["GET", "POST"].contains($0.method) })
        #expect(recorder.requests.filter { $0.method == "POST" }.map(\.path) == ["/auth/v1/token", "/auth/v1/logout"])
    }

    @Test func theWebWritesNothingForTheseAccountsEither() {
        // The vectors record what the web's own unlock wrote. For these accounts it
        // wrote nothing, so zero writes here matches the web.
        for name in Self.accounts {
            #expect(VectorAccounts.named(name).attempts.allSatisfy { $0.writes.isEmpty }, "\(name)")
        }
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

    /// 169-5: an account with no key anywhere is set up on the phone. One with a key that is
    /// in no row is not: setup would make a second key. Reaching either screen writes nothing.
    @Test(arguments: [("no-salt", AppSession.Screen.setUp), ("no-salt-with-vault", .locked)])
    func onlyAnAccountWithNoKeyAnywhereSeesSetup(name: String, screen: AppSession.Screen) async {
        let account = VectorAccounts.named(name)
        let recorder = Recorder()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)

        #expect(session.screen == screen)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        let expected = screen == .setUp
            ? ["POST /auth/v1/token?grant_type=password", "GET vault", "GET /auth/v1/user", "GET /rest/v1/schema_version?select=min_ios_version"]
            : ["POST /auth/v1/token?grant_type=password", "GET vault", "GET /auth/v1/user"]
        #expect(recorder.requests.map(\.description) == expected)
    }

    /// The setup check at sign-in failed, so the unlock screen shows. An unlock then finds
    /// what the setup check would have.
    @Test(arguments: [("no-salt", AppSession.Screen.setUp, String?.none), ("no-salt-with-vault", .locked, UnlockCopy.keyNotInTable)])
    func anUnlockThatFindsNoRowRoutesAsTheSetupCheck(name: String, screen: AppSession.Screen, notice: String?) async {
        let account = VectorAccounts.named(name)
        let recorder = Recorder()
        recorder.server.add(account)
        recorder.server.failAccountRead(afterSkipping: 0, with: URLError(.notConnectedToInternet))
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        #expect(session.screen == .locked)
        await session.unlock(passphrase: "Fake unlock passphrase 169")
        #expect(session.screen == screen)
        #expect(session.unlockNoticeText == notice)
        await session.followUpsFinished()
        #expect(recorder.writes.isEmpty && recorder.markers == 0)
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    /// No answer to either request of the read, at sign-in and at the unlock: never setup.
    @Test(arguments: ["the row", "the user"], [URLError.Code.notConnectedToInternet, .timedOut, .badServerResponse])
    func aNewAccountThatCannotBeReadNeverSeesSetup(part: String, failure: URLError.Code) async {
        let account = VectorAccounts.named("no-salt")
        let recorder = Recorder()
        recorder.server.add(account)
        let session = AppSession(gateway: recorder.gateway())
        await session.start()
        let reply = FakeSupabaseServer.Reply.failure(URLError(failure))
        if part == "the row" { recorder.server.scriptAccountReads(reply, reply) } else { recorder.server.scriptUserReads(reply, reply) }
        await session.signIn(email: account.email, password: VectorAccounts.password)
        #expect(session.screen == .locked)
        await session.unlock(passphrase: "Fake unlock passphrase 169")
        #expect(session.screen == .locked)
        #expect(session.unlockNoticeText == (failure == .badServerResponse ? UnlockCopy.generic : UnlockCopy.network))
        // The server answers again.
        await session.unlock(passphrase: "Fake unlock passphrase 169")
        #expect(session.screen == .setUp)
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
        recorder.server.expireTokens(userId: account.userId)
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
        let before = recorder.requests.count
        let relaunched = AppSession(gateway: recorder.gateway(storage: storage))
        await relaunched.start()
        let afterRelaunch = recorder.requests.dropFirst(before).map(\.description)

        #expect(relaunched.screen == .signIn)
        #expect(relaunched.keyHolder.isEmpty)
        #expect(storage.isEmpty, "the refused session is cleared")
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
        #expect(afterRelaunch.contains("POST /auth/v1/token?grant_type=refresh_token"), "\(afterRelaunch)")
        #expect(!afterRelaunch.contains("GET vault"), "no read is tried with a refused session")
    }

    @Test func restoreNeverReturnsAUserForARefusedExpiredSession() async {
        // supabase-swift also refreshes an expired stored session by itself when the
        // client is made, so the screen ends on sign-in either way. This asks the gateway
        // directly: it must not hand back the stored user for a session it could not
        // refresh.
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        recorder.server.tokenLifetime = 5
        let storage = InMemoryAuthStorage()
        _ = try? await recorder.gateway(storage: storage).signIn(email: account.email, password: VectorAccounts.password)
        recorder.server.revokeAll(userId: account.userId)

        let relaunched = recorder.gateway(storage: storage)
        let restored: SignedInUser?
        do {
            restored = try await relaunched.restoreSession()
        } catch {
            #expect(error as? AuthGatewayError == .sessionRejected)
            restored = nil
        }
        #expect(restored == nil)
        #expect(storage.isEmpty)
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
        // 169-2 allows the PKCE code exchange (Google and GitHub sign-in). Other grants
        // stay refused until a session adds them.
        #expect(policy.violation(request("POST", "/auth/v1/token", ["grant_type": "pkce"])) == nil)
        #expect(policy.violation(request("POST", "/auth/v1/token", ["grant_type": "id_token"])) != nil)
        #expect(policy.violation(request("POST", "/auth/v1/token", [:])) != nil)
        #expect(policy.violation(request("POST", "/auth/v1/signup")) != nil)
        #expect(policy.violation(request("POST", "/auth/v1/recover")) != nil)
        #expect(policy.violation(request("POST", "/functions/v1/delete-account")) != nil)
        #expect(policy.violation(request("POST", "/storage/v1/object/x")) != nil)
    }
}

/// Passing trouble keeps the session; only a refusal ends it. Each test fails on the code
/// before the fix in review of PR 335.
@MainActor
@Suite("Recording client: what signs a user out")
struct RecordingClientSessionKeepingTests {
    static let rateLimited = FakeSupabaseServer.Reply.json(status: 429, ["code": .string("over_request_rate_limit"), "message": .string("Request rate limit reached")])
    static let timedOut = FakeSupabaseServer.Reply.json(status: 408, ["code": .string("request_timeout"), "message": .string("Request timeout")])
    static let refusedToken = FakeSupabaseServer.Reply.json(status: 401, ["code": .string("bad_jwt"), "message": .string("invalid JWT: token is expired")])

    /// A first launch that signs in with tokens that expire at once, so the next launch
    /// has to refresh.
    func signedInWithAnExpiredToken(_ recorder: Recorder, _ storage: InMemoryAuthStorage) async -> VectorAccounts.Account {
        let account = VectorAccounts.named("migrated")
        recorder.server.add(account)
        recorder.server.tokenLifetime = 5
        let first = AppSession(gateway: recorder.gateway(storage: storage))
        await first.start()
        await first.signIn(email: account.email, password: VectorAccounts.password)
        return account
    }

    @Test(arguments: ["429", "408"])
    func aRefreshThatIsRateLimitedOrTimesOutAtLaunchKeepsTheSession(status: String) async {
        let recorder = Recorder()
        let storage = InMemoryAuthStorage()
        _ = await signedInWithAnExpiredToken(recorder, storage)
        let reply = status == "429" ? Self.rateLimited : Self.timedOut
        recorder.server.scriptRefreshes(reply, reply, reply, reply)

        let relaunched = AppSession(gateway: recorder.gateway(storage: storage))
        await relaunched.start()

        #expect(relaunched.screen == .locked)
        #expect(!storage.isEmpty, "a \(status) is not a sign-out")
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func aRateLimitedReadDuringUnlockKeepsTheSession() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let storage = InMemoryAuthStorage()
        let session = AppSession(gateway: recorder.gateway(storage: storage))
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)

        recorder.server.scriptAccountReads(Self.rateLimited)
        await session.unlock(passphrase: account.rightPassphrase)

        #expect(session.screen == .locked)
        #expect(session.unlockNoticeText == UnlockCopy.generic)
        #expect(!storage.isEmpty)
        await session.unlock(passphrase: account.rightPassphrase)
        #expect(session.screen == .unlocked, "the next try works")
    }

    @Test func aTokenRefusedWhileTheRefreshTokenIsGoodRefreshesAndKeepsTheSession() async {
        // A phone clock running slow: the SDK thinks the access token is live, the
        // server does not.
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let storage = InMemoryAuthStorage()
        let session = AppSession(gateway: recorder.gateway(storage: storage))
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)
        let before = recorder.requests.count

        recorder.server.scriptAccountReads(Self.refusedToken)
        await session.unlock(passphrase: account.rightPassphrase)

        #expect(session.screen == .unlocked)
        #expect(!storage.isEmpty)
        #expect(recorder.linesWithoutMarker.dropFirst(before) == [
            "GET vault",
            "POST /auth/v1/token?grant_type=refresh_token",
            "GET vault",
        ])
        #expect(recorder.violations.isEmpty, "\(recorder.violations)")
    }

    @Test func aTokenRefusedWhoseRefreshIsRefusedToSignsOut() async {
        let account = VectorAccounts.named("migrated")
        let recorder = Recorder()
        recorder.server.add(account)
        let storage = InMemoryAuthStorage()
        let session = AppSession(gateway: recorder.gateway(storage: storage))
        await session.start()
        await session.signIn(email: account.email, password: VectorAccounts.password)

        recorder.server.revokeAll(userId: account.userId)
        recorder.server.expireTokens(userId: account.userId)
        await session.unlock(passphrase: account.rightPassphrase)

        #expect(session.screen == .signIn)
        #expect(session.keyHolder.isEmpty)
        #expect(storage.isEmpty)
    }

    @Test func aLateRefusalForASignedOutUserLeavesTheNextUsersSessionAlone() async throws {
        let first = VectorAccounts.named("migrated")
        let second = VectorAccounts.named("migrated-other-user")
        let recorder = Recorder()
        recorder.server.add(first)
        recorder.server.add(second)
        let storage = InMemoryAuthStorage()
        let gateway = recorder.gateway(storage: storage)
        _ = try await gateway.signIn(email: first.email, password: VectorAccounts.password)

        // The first user's read is held on the wire.
        let held = HeldReply()
        recorder.server.holdNextAccountRead(held)
        let reader = gateway.metadataReader
        let reading = Task { try await reader.readAccount() }
        await held.untilArrived()

        // The first user signs out, their token runs out, and the second signs in.
        await gateway.signOut()
        recorder.server.expireTokens(userId: first.userId)
        _ = try await gateway.signIn(email: second.email, password: VectorAccounts.password)
        let secondSession = storage.snapshot
        let before = recorder.requests.count

        // Now the first user's read is answered: 401, their token is gone.
        held.open()
        _ = try? await reading.value

        #expect(storage.snapshot == secondSession, "the second user's session is untouched")
        #expect(gateway.client.auth.currentSession?.user.id.uuidString.lowercased() == second.userId)
        #expect(!recorder.requests.dropFirst(before).contains { $0.description.contains("refresh_token") || $0.path == "/auth/v1/logout" })
        let account = try await reader.readAccount()
        #expect(account.userId.value == second.userId)
    }
}
