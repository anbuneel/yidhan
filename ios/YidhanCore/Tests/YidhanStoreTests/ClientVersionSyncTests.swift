import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

@Suite("Sync & letters: minimum client version gate")
@MainActor
struct ClientVersionSyncTests {
    private func saveNewNote(in harness: HostHarness, title: String, html: String) throws -> LowercaseUUID {
        let opened = try #require(harness.session.newNote())
        guard case .editable(let note) = opened.opening else {
            Issue.record("newNote was not editable")
            throw HostHarness.OpenFailure.notEditable
        }
        let encrypted = try harness.write.encrypted(note.noteId.value, title: title, html: html)
        try opened.store.apply(NoteWrite(noteId: note.noteId, userId: Kit.testUser, encrypted: encrypted, isNewNote: true, savedAt: Date()))
        return note.noteId
    }
    @Test func missingMinIosVersionColumn42703FailsOpenAndNeverBecomesDatabaseBehind() async throws {
        let gate = ClientVersionGate(clientVersion: 1)
        let harness = try await HostHarness(clientVersionGate: gate)
        // Schema version is fine (2), but min_ios_version column does not exist yet (42703).
        harness.fake.schemaVersion = 2
        harness.fake.minIosVersion = nil

        await harness.unlockAndSettle()

        #expect(harness.session.databaseBehind == nil)
        #expect(harness.session.clientOutdated == nil)
        #expect(!harness.host.schemaGate.blocksWrites)
        #expect(!gate.blocksSends)

        // Separate request for min_ios_version was sent, and writes still send.
        let versionQueries = harness.fake.restRequests
            .filter { $0.table == "schema_version" }
            .compactMap { req in req.query.first { $0.0 == "select" }?.1 }
        #expect(versionQueries.contains("version"))
        #expect(versionQueries.contains("min_ios_version"))

        let noteId = try saveNewNote(in: harness, title: "Allowed", html: "<p>Works</p>")
        await harness.session.settle()
        #expect(harness.session.storedNote(noteId)?.syncStatus == "synced")
    }

    @Test func outdatedClientBlocksSendsWhileKeepingLocalSavesAndPullsAllowed() async throws {
        let storage = InMemoryClientVersionFloorStorage()
        let gate = ClientVersionGate(clientVersion: 1, storage: storage)
        let harness = try await HostHarness(clientVersionGate: gate)
        harness.fake.minIosVersion = 2

        let remoteId = try harness.serverNote(title: "From server", html: "<p>Pulled</p>")
        await harness.unlockAndSettle()

        // Client is outdated, NOT databaseBehind.
        #expect(harness.session.databaseBehind == nil)
        #expect(harness.session.clientOutdated?.client == 1)
        #expect(harness.session.clientOutdated?.min == 2)
        #expect(storage.readFloor() == 2)
        #expect(harness.session.mayEdit)

        // Pull succeeded even though the client is outdated!
        let pulled = try #require(harness.session.storedNote(LowercaseUUID(remoteId)!))
        #expect(pulled.syncStatus == "synced")

        // checkWritable stays separate from the send gate.
        #expect(throws: Never.self) {
            try harness.store.checkWritable(Kit.testUser)
        }

        // Local note save succeeds and queues, but zero write requests go to the server.
        harness.fake.clearLog()
        let localId = try saveNewNote(in: harness, title: "Local draft", html: "<p>Saved on phone</p>")
        await harness.session.settle()

        let localRow = try #require(harness.session.storedNote(localId))
        #expect(localRow.syncStatus == "pending")
        let noteWrites = harness.fake.restRequests.filter { $0.table == "notes" && $0.method != "GET" }
        #expect(noteWrites.isEmpty)

        // Queued entry was not retried or blocked.
        let status = try harness.store.syncQueueStatus()
        #expect(status.pending == 1)
        #expect(status.blocked == 0)

        // Retry blocked changes is also refused with .clientOutdated.
        let retryOutcome = await harness.session.retryBlockedChanges()
        #expect(retryOutcome == .notStarted(.clientOutdated))

        // Offline drop retains the confirmed outdated floor.
        harness.reachability.report(false)
        await harness.until { harness.session.networkOffline }
        _ = await harness.session.refreshClientVersion()
        #expect(harness.session.clientOutdated?.min == 2)
        #expect(gate.blocksSends)

        // Lowering min_ios_version on the server unblocks and sends the queued local edit
        // when the network returns (reconnect rechecks without caching).
        harness.fake.minIosVersion = 1
        harness.reachability.report(true)
        await harness.until { !harness.session.networkOffline }
        await harness.session.settle()
        await harness.session.checkClientVersionAndResume()
        await harness.session.settle()

        #expect(harness.session.clientOutdated == nil)
        #expect(!gate.blocksSends)
        #expect(storage.readFloor() == nil)
        #expect(harness.session.storedNote(localId)?.syncStatus == "synced")
    }

    @Test func rechecksOnPushAndForegroundWithoutCachingOkForever() async throws {
        let gate = ClientVersionGate(clientVersion: 1)
        let harness = try await HostHarness(clientVersionGate: gate)
        harness.fake.minIosVersion = 1

        await harness.unlockAndSettle()
        #expect(harness.session.clientOutdated == nil)

        // First save sends while min_ios_version == 1.
        let firstId = try saveNewNote(in: harness, title: "First", html: "<p>One</p>")
        await harness.session.settle()
        #expect(harness.session.storedNote(firstId)?.syncStatus == "synced")

        // Server raises min_ios_version = 2 while the session is already open.
        harness.fake.minIosVersion = 2
        harness.fake.clearLog()

        // Next local save triggers performPush -> rechecks min_ios_version -> blocks send!
        let secondId = try saveNewNote(in: harness, title: "Second", html: "<p>Two</p>")
        await harness.session.settle()

        #expect(harness.session.clientOutdated?.min == 2)
        #expect(harness.session.storedNote(secondId)?.syncStatus == "pending")
        let noteWrites = harness.fake.restRequests.filter { $0.table == "notes" && $0.method != "GET" }
        #expect(noteWrites.isEmpty)
    }

    @Test func lettersBlockCreateAndExpiryChangeWhileAllowingStopSharingWhenOutdated() async throws {
        let gate = ClientVersionGate(clientVersion: 1)
        let harness = try await HostHarness(clientVersionGate: gate)
        harness.fake.minIosVersion = 1
        let noteId = try await harness.syncedNoteWithTags()

        // Create a live letter while up to date.
        _ = try await harness.liveLetter(noteId)

        // Server raises min_ios_version = 2.
        harness.fake.minIosVersion = 2
        _ = await harness.session.refreshClientVersion()
        #expect(harness.session.clientOutdated?.min == 2)

        let model = try harness.letterModel(noteId)
        await model.load()

        // Reading the existing letter succeeds; createRefusal is .clientOutdated.
        #expect(model.phase == .ready)
        #expect(model.state().isLive)
        #expect(model.createRefusal == .clientOutdated)
        #expect(!model.mayChangeExpiry)

        // Creating / replacing a letter and changing expiry are both blocked with zero writes.
        harness.fake.clearLog()
        await model.create()
        await model.changeExpiry(to: .thirtyDays)
        #expect(model.createsStarted == 0)
        #expect(model.expiryChangesStarted == 0)
        #expect(harness.shareWrites.isEmpty)

        // Stop sharing (revoke) MUST still succeed while outdated!
        await model.revoke()
        #expect(model.revokesStarted == 1)
        #expect(model.notice == .stopped)
        #expect(!model.state().isLive)
        model.close()
    }

    @Test func unsentWorkSurvivesSessionCloseAndRestartAndSendsAfterUpgradeWithoutLeaking() async throws {
        let storage = InMemoryClientVersionFloorStorage()
        let oldGate = ClientVersionGate(clientVersion: 1, storage: storage)
        let harness = try await HostHarness(clientVersionGate: oldGate)
        harness.fake.minIosVersion = 2
        await harness.unlockAndSettle()

        // Save an unsent edit while outdated.
        let noteId = try saveNewNote(in: harness, title: "Preserved", html: "<p>Must survive</p>")
        await harness.session.settle()
        #expect(harness.session.storedNote(noteId)?.syncStatus == "pending")
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))

        // Automatic session end / restart closes vault WITHOUT calling clearLocalData.
        harness.host.vaultClosing()
        #expect(harness.host.unsentWork(for: Kit.testUser) == .notes(1))

        // Another account sees zero unsent work from user A.
        let otherUser = LowercaseUUID("e0000000-0000-4000-8000-0000000000bb")!
        #expect(harness.host.unsentWork(for: otherUser) == .nothing)

        // App upgrades to build 2 with the same directory and floor storage.
        let upgradedGate = ClientVersionGate(clientVersion: 2, storage: storage)
        #expect(!upgradedGate.blocksSends)
        #expect(storage.readFloor() == nil)

        let write = harness.write
        let upgradedHost = NoteSyncHost(
            testAccount: Kit.testAccount,
            directory: harness.directory,
            clientVersionGate: upgradedGate,
            makeParts: { userId in
                let server = try write.server(user: userId, testAccount: Kit.testAccount)
                let letters = try write.letters(user: userId, testAccount: Kit.testAccount)
                return NoteSyncParts(
                    server: server,
                    realtime: FakeRealtimeSource(),
                    readSchema: { await server.readSchemaVersion() },
                    readClientVersion: { await server.readMinIosVersion() },
                    letters: letters
                )
            }
        )
        let keyHolder = VaultKeyHolder()
        keyHolder.hold(Kit.key(), for: Kit.testUser)
        #expect(upgradedHost.vaultOpened(userId: Kit.testUser, keyHolder: keyHolder))
        await upgradedHost.session?.settle()

        // The preserved edit now syncs cleanly!
        #expect(upgradedHost.session?.storedNote(noteId)?.syncStatus == "synced")
        upgradedHost.vaultClosing()
    }
}
