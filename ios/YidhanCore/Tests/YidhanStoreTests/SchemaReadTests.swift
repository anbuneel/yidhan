import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// 168-5: the schema check's read over PostgREST, against the fake server.

@Suite("Schema version read", .serialized)
struct SchemaReadTests {
    @Test func theRowsVersionIsRead() async throws {
        let harness = try await WriteHarness.make()
        let read = await (try harness.server()).readSchemaVersion()
        #expect(read == .version(1))
        let request = try #require(harness.fake.restRequests.last)
        #expect(request.method == "GET")
        #expect(request.table == "schema_version")
        #expect(request.value("select") == "version")
        #expect(SchemaGuard.classify(read) == .ok(appliedVersion: 1))
    }

    @Test func aBehindDatabaseReadsBehind() async throws {
        let harness = try await WriteHarness.make()
        harness.fake.schemaVersion = 0
        let read = await (try harness.server()).readSchemaVersion()
        #expect(SchemaGuard.classify(read) == .databaseBehind(appliedVersion: 0, requiredVersion: SchemaGuard.requiredVersion))
    }

    @Test func aMissingTableReadsAsVersionZero() async throws {
        let harness = try await WriteHarness.make()
        harness.fake.schemaVersion = nil
        let read = await (try harness.server()).readSchemaVersion()
        #expect(read == .failed(code: "PGRST205", message: "Could not find the table 'public.schema_version' in the schema cache"))
        #expect(SchemaGuard.classify(read) == .databaseBehind(appliedVersion: 0, requiredVersion: SchemaGuard.requiredVersion))
    }

    @Test func offlineFailsOpen() async throws {
        let harness = try await WriteHarness.make()
        harness.fake.script(.failure(URLError(.notConnectedToInternet))) { $0.table == "schema_version" }
        let read = await (try harness.server()).readSchemaVersion()
        #expect(read == .offline)
        #expect(!SchemaGuard.blocksWrites(SchemaGuard.classify(read)))
    }

    /// With the editing switch read as off. Switch on: `RealAccountEditingTests`.
    @Test func switchOffAnotherAccountSendsNothing() async throws {
        let harness = try await WriteHarness.make()
        harness.fake.clearLog()
        #expect(throws: SupabaseNoteWriteServer.BuildError.editingNotAllowed) {
            _ = try harness.server(user: Kit.otherUser, testAccount: Kit.testAccount.withSwitchOff)
        }
        #expect(harness.fake.restRequests.isEmpty)
    }
}
