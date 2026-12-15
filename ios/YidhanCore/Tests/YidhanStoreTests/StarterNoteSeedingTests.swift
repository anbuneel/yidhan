import Foundation
import GRDB
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The starter notes written after setup on this device, through the real host, store,
// transport and `SupabaseNoteWriteServer` over the fake PostgREST. The cases where
// nothing may be written come first.

@MainActor
@Suite("Starter notes: where they should not be written", .serialized)
struct StarterNoteSeedingShouldNotFireTests {
    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test(arguments: [TestAccountSetting.none.withSwitchOff, TestAccountSetting(userId: Kit.otherUser).withSwitchOff])
    func switchOffAnotherAccountGetsNoFileNoQueueAndNoRequest(setting: TestAccountSetting) async throws {
        let harness = try await HostHarness(testAccount: setting)
        harness.fake.clearLog()
        #expect(!harness.unlock())
        #expect(!harness.host.writesNotes(for: Kit.testUser))
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.files().isEmpty, "no database file")
        #expect(harness.host.opens == 0)
        #expect(harness.fake.restRequests.isEmpty, "no request at all")
    }

    @Test func noOpenSyncWritesNothing() async throws {
        let harness = try await HostHarness()
        // Locked: nothing is open.
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        #expect(harness.files().isEmpty)
    }

    @Test func aLockBeforeTheSeedWritesNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        harness.lock()
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        let reopened = try Kit.open(harness.directory)
        defer { try? reopened.close() }
        #expect(try reopened.queueEntries().isEmpty)
        #expect(try reopened.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser).isEmpty)
    }

    @Test func anotherUsersSeedOnTheOpenSyncWritesNothing() async throws {
        let harness = try await HostHarness(testAccount: TestAccountSetting(userId: Kit.testUser))
        await harness.unlockAndSettle()
        #expect(!harness.host.seedStarterNotes(userId: Kit.otherUser, keys: Kit.key()))
        #expect(try harness.store.queueEntries().isEmpty)
        #expect(try harness.store.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser).isEmpty)
    }

    /// Writes made for another user never reach this user's store, even called directly.
    @Test func theStoreRefusesWritesMadeForAnotherUser() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        let writes = try StarterNotes.writes(userId: Kit.otherUser, keys: Kit.key(), keysUserId: Kit.otherUser, now: Date())
        #expect(throws: (any Error).self) { try harness.store.seedStarterNotes(writes) }
        #expect(try harness.store.queueEntries().isEmpty)
    }

    @Test func anAccountThatAlreadyHasANoteGetsNone() async throws {
        let harness = try await HostHarness()
        try harness.serverNote()
        await harness.unlockAndSettle()
        #expect(try harness.store.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser).count == 1)
        harness.fake.clearLog()
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        #expect(try harness.store.queueEntries().isEmpty)
        await harness.session.settle()
        #expect(harness.writeRequests.isEmpty)
    }

    @Test func aSecondSeedWritesNothingMore() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        #expect(harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        let entries = try harness.store.queueEntries()
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        #expect(try harness.store.queueEntries() == entries)
        // After they synced, too: the store is not empty.
        await harness.session.settle()
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        await harness.session.settle()
        #expect(harness.fake.notes.count == 2)
    }

    /// A write refused mid-transaction leaves nothing: the last one fails, and the ones
    /// before it are not kept either.
    @Test func aFailureHalfwayKeepsNoneOfThem() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        var writes = try StarterNotes.writes(userId: Kit.testUser, keys: Kit.key(), keysUserId: Kit.testUser, now: Date())
        // An edit of a note that has no row: refused once the first two are written.
        let edit = try NoteSavePipeline.prepare(
            title: "Fake", html: "<p>Fake</p>", for: Kit.existing("<p>Fake</p>"), keys: Kit.key(), keysUserId: Kit.testUser, now: Date()
        )
        writes.append(StarterNotes.Write(write: edit, pinned: false))
        #expect(throws: (any Error).self) { try harness.store.seedStarterNotes(writes) }
        #expect(try harness.store.queueEntries().isEmpty)
        #expect(try harness.store.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser).isEmpty)
    }
}

@MainActor
@Suite("Starter notes", .serialized)
struct StarterNoteSeedingTests {
    @Test func theyAreWrittenEncryptedQueuedAndSyncedOnce() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        #expect(harness.host.writesNotes(for: Kit.testUser))
        let changesBefore = harness.localChanges
        #expect(harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        #expect(harness.localChanges > changesBefore, "the library reloads")

        // Local: two notes, the welcome pinned, in the web's order of creation.
        let library = try harness.store.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser)
        #expect(Set(library.map(\.title)) == Set(StarterNotes.notes.map(\.title)))
        let welcome = try #require(library.first { $0.title == "Welcome to Yidhan" })
        let things = try #require(library.first { $0.title == "Things you can type" })
        #expect(welcome.pinned && !things.pinned)
        #expect(welcome.content == StarterNotes.notes[0].content)
        let welcomeCreated = try #require(welcome.createdAt)
        let thingsCreated = try #require(things.createdAt)
        #expect(welcomeCreated < thingsCreated)

        // The rows hold ciphertext only.
        let row = try #require(try harness.store.note(id: welcome.id))
        #expect(row.fields.title == "" && row.fields.content == "")
        #expect(!(row.fields.encryptedPayload ?? "").contains("Welcome"))

        // Queued: two creates and one pin, nothing else.
        let entries = try harness.store.queueEntries()
        #expect(entries.map(\.operation).sorted() == ["create", "create", "pin"])
        #expect(entries.allSatisfy { $0.entityType == "note" })
        #expect(entries.first { $0.operation == "pin" }?.entityId == welcome.id.value)
        #expect(entries.filter { $0.operation == "create" }.allSatisfy { !$0.payload.contains("Welcome") && !$0.payload.contains("Things") })

        // Synced by the engine: two rows on the server, the welcome pinned.
        await harness.session.settle()
        await harness.until { harness.fake.notes.count == 2 && harness.fake.note(welcome.id.value)?.pinned == true }
        #expect(harness.fake.notes.count == 2)
        #expect(harness.fake.note(welcome.id.value)?.pinned == true)
        #expect(harness.fake.note(things.id.value)?.pinned == false)
        #expect(harness.fake.notes.allSatisfy { $0.title.isEmpty && $0.content.isEmpty })
        #expect(harness.fake.violations.isEmpty, "\(harness.fake.violations)")
        await harness.until { (try? harness.store.queueEntries().isEmpty) == true }
        #expect(try harness.store.queueEntries().isEmpty)
    }

    /// A lock and a fresh unlock, as a second launch: still two, nothing written again.
    @Test func aLaterUnlockSeedsNothing() async throws {
        let harness = try await HostHarness()
        await harness.unlockAndSettle()
        #expect(harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        await harness.session.settle()
        harness.lock()
        await harness.unlockAndSettle()
        #expect(!harness.host.seedStarterNotes(userId: Kit.testUser, keys: Kit.key()))
        await harness.session.settle()
        #expect(harness.fake.notes.count == 2)
        #expect(try harness.store.localLibrary(keys: Kit.key(), keysUserId: Kit.testUser).count == 2)
    }
}
