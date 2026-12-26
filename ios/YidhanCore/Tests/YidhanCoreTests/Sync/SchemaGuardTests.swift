import Foundation
import Testing
@testable import YidhanCore

// Web reference: src/services/schemaVersion.test.ts. The web test names are kept.
@Suite("Schema guard: evaluateSchemaCompatibility and blocksWrites")
struct SchemaGuardEvaluateTests {
    @Test func allowsWritesWhenTheDatabaseIsAtTheRequiredLevel() {
        #expect(SchemaGuard.evaluate(appliedVersion: 3, requiredVersion: 3) == .ok(appliedVersion: 3))
    }

    @Test func allowsWritesWhenTheDatabaseIsAheadOfTheClient() {
        #expect(SchemaGuard.evaluate(appliedVersion: 4, requiredVersion: 3) == .ok(appliedVersion: 4))
    }

    @Test func refusesWritesWhenTheClientIsAheadOfTheDatabase() {
        #expect(SchemaGuard.evaluate(appliedVersion: 2, requiredVersion: 3) == .databaseBehind(appliedVersion: 2, requiredVersion: 3))
    }

    @Test func defaultsToTheVersionThisBuildRequires() {
        // The table of the key records.
        #expect(SchemaGuard.requiredVersion == 2)
        #expect(SchemaGuard.evaluate(appliedVersion: SchemaGuard.requiredVersion) == .ok(appliedVersion: 2))
        #expect(SchemaGuard.blocksWrites(SchemaGuard.evaluate(appliedVersion: SchemaGuard.requiredVersion - 1)))
    }

    @Test func blocksOnlyOnADefiniteMismatch() {
        #expect(SchemaGuard.blocksWrites(.databaseBehind(appliedVersion: 1, requiredVersion: 2)))
        #expect(!SchemaGuard.blocksWrites(.ok(appliedVersion: 2)))
        #expect(!SchemaGuard.blocksWrites(.unknown(.offline)))
        #expect(!SchemaGuard.blocksWrites(.unknown(.unreachable)))
        #expect(!SchemaGuard.blocksWrites(.unknown(.notProvisioned)))
    }
}

@Suite("Schema guard: checkSchemaCompatibility")
struct SchemaGuardClassifyTests {
    @Test func readsTheAppliedVersionAndComparesIt() {
        #expect(SchemaGuard.classify(.version(5), requiredVersion: 5) == .ok(appliedVersion: 5))
    }

    @Test func reportsADatabaseBehindTheClient() {
        #expect(SchemaGuard.classify(.version(1), requiredVersion: 2) == .databaseBehind(appliedVersion: 1, requiredVersion: 2))
    }

    @Test func doesNotEvenAskWhenTheDeviceIsOffline() {
        #expect(SchemaGuard.classify(.offline, requiredVersion: 2) == .unknown(.offline))
    }

    @Test func failsOpenWhenTheQueryErrors() {
        #expect(SchemaGuard.classify(.failed(code: "08006", message: "connection failure"), requiredVersion: 2) == .unknown(.unreachable))
    }

    @Test func failsOpenWhenTheCallThrows() {
        #expect(SchemaGuard.classify(.threw, requiredVersion: 2) == .unknown(.unreachable))
    }

    @Test func treatsAMissingTableAsVersion0WhichIsARealAnswer() {
        let read = SchemaVersionRead.failed(code: "42P01", message: #"relation "schema_version" does not exist"#)
        #expect(SchemaGuard.classify(read, requiredVersion: 1) == .databaseBehind(appliedVersion: 0, requiredVersion: 1))
        for code in ["42703", "PGRST205"] {
            #expect(SchemaGuard.classify(.failed(code: code, message: nil), requiredVersion: 1) == .databaseBehind(appliedVersion: 0, requiredVersion: 1))
        }
    }

    @Test func recognisesPostgRESTReportingTheTableThroughItsMessage() {
        let read = SchemaVersionRead.failed(code: nil, message: "Could not find the table 'public.schema_version' in the schema cache")
        #expect(SchemaGuard.classify(read, requiredVersion: 1) == .databaseBehind(appliedVersion: 0, requiredVersion: 1))
        // A message about another table is not a missing schema_version.
        let other = SchemaVersionRead.failed(code: nil, message: "Could not find the table 'public.notes' in the schema cache")
        #expect(SchemaGuard.classify(other, requiredVersion: 1) == .unknown(.unreachable))
    }

    @Test func doesNotBlockABuildThatRequiresNothingEvenWithNoTable() {
        let read = SchemaVersionRead.failed(code: "42P01", message: #"relation "schema_version" does not exist"#)
        #expect(SchemaGuard.classify(read, requiredVersion: 0) == .ok(appliedVersion: 0))
    }

    @Test func failsOpenWhenTheTableExistsButWasNeverSeeded() {
        #expect(SchemaGuard.classify(.noUsableRow, requiredVersion: 2) == .unknown(.notProvisioned))
    }

    @Test func theGateStartsOpenAndClosesOnlyOnADefiniteMismatch() {
        let gate = SchemaGate()
        #expect(gate.compatibility == .unknown(.unreachable))
        #expect(!gate.blocksWrites)
        gate.update(SchemaGuard.classify(.version(0)))
        #expect(gate.blocksWrites)
        gate.update(SchemaGuard.classify(.threw))
        #expect(!gate.blocksWrites)
    }
}

// Web reference: isRetryableError and getErrorMessage in src/services/syncEngine.ts,
// through the queue tests that exercise them.
@Suite("Sync failure: retry by structured code")
struct SyncFailureTests {
    @Test func retriesTransientHTTPStatuses() {
        for status in [408, 425, 429, 500, 502, 503, 504] {
            #expect(SyncFailure.server(status: status, code: nil, message: "x").isRetryable, "\(status)")
        }
        for status in [400, 401, 403, 404, 409, 422] {
            #expect(!SyncFailure.server(status: status, code: nil, message: "x").isRetryable, "\(status)")
        }
    }

    @Test func retriesTransientPostgresCodes() {
        for code in ["40001", "40P01", "55P03", "23503", "PGRST301"] {
            #expect(SyncFailure.server(status: nil, code: code, message: "x").isRetryable, "\(code)")
        }
        for code in ["42501", "23505", "23514", "PGRST116", "22P02"] {
            #expect(!SyncFailure.server(status: nil, code: code, message: "x").isRetryable, "\(code)")
        }
    }

    @Test func retriesTransientTransportFailuresAndNotPermanentOnes() {
        for code: URLError.Code in [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed] {
            #expect(SyncFailure.transport(URLError(code)).isRetryable)
        }
        for code: URLError.Code in [.badURL, .unsupportedURL, .serverCertificateUntrusted, .userAuthenticationRequired] {
            #expect(!SyncFailure.transport(URLError(code)).isRetryable)
        }
    }

    // Web: 'does not retry a server error merely because its message says network'
    @Test func doesNotRetryAServerErrorMerelyBecauseItsMessageSaysNetwork() {
        for message in ["network access is forbidden by policy", "timeout", "Failed to fetch", "connection reset"] {
            #expect(!SyncFailure.server(status: 400, code: "42501", message: message).isRetryable)
            #expect(!SyncFailure(message: message).isRetryable)
        }
    }

    @Test func aCancellationIsNotARetry() {
        #expect(SyncFailure.cancelled.isCancellation)
        #expect(!SyncFailure.cancelled.isRetryable)
        #expect(SyncFailure.transport(URLError(.cancelled)).isCancellation)
        #expect(!SyncFailure.transport(URLError(.cancelled)).isRetryable)
    }

    @Test func anExplicitRetryKeepsItsReason() {
        let failure = SyncFailure.retryable("Rebuilt note not yet confirmed")
        #expect(failure.isRetryable)
        #expect(failure.lastErrorText == "Rebuilt note not yet confirmed")
    }

    // Web: 'keeps the Postgres error code in lastError so a block can be diagnosed'
    @Test func keepsThePostgresErrorCodeInLastError() {
        #expect(SyncFailure.server(status: 403, code: "42501", message: " new row violates row-level security ").lastErrorText == "[42501] new row violates row-level security")
        #expect(SyncFailure.server(status: 500, code: nil, message: "  ").lastErrorText == "Unknown sync failure")
    }
}
