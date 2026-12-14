import Foundation
import Testing
@testable import YidhanCore

// "Retry blocked changes": the line's words and the reason. Web reference:
// src/utils/syncErrorMessages.test.ts, src/components/SyncIndicator.test.tsx and
// src/hooks/useSyncStatus.test.ts. Every title, word, token and key here is made up.

@Suite("Sync line: where it should not fire")
struct SyncStatusLineShouldNotFireTests {
    static let secrets = [
        "Fake secret title", "Fake secret words", "eyJhbGciOiJIUzI1NiJ9.fake-token", "sk-fake-api-key",
        "00112233445566778899aabbccddeeff", "0a0b0c0d-1111-4222-8333-0000000167a6",
    ]

    /// Recorded errors that carry a title, words, a token, a key and an id, in each shape
    /// a blocked entry can hold.
    static let leakyErrors: [String] = [
        "[42501] new row violates row-level security policy for note Fake secret title eyJhbGciOiJIUzI1NiJ9.fake-token",
        "[23503] foreign key: <p>Fake secret words</p> 00112233445566778899aabbccddeeff",
        "[P0001] plaintext body Fake secret title sk-fake-api-key",
        "Created note 0a0b0c0d-1111-4222-8333-0000000167a6 did not appear on the server Fake secret words",
        "Tag 0a0b0c0d-1111-4222-8333-0000000167a6 waits: this device's write for tag sk-fake-api-key is blocked and may free the name",
        "[23514] chk_notes_e2ee_only Fake secret title",
        "Fake secret title eyJhbGciOiJIUzI1NiJ9.fake-token sk-fake-api-key 00112233445566778899aabbccddeeff",
        "Local store write failed: SQLite error 19: Fake secret words",
        "The network connection was lost. Fake secret title",
    ]

    @Test(arguments: leakyErrors)
    func theReasonNeverCarriesATitleWordsATokenOrAKey(raw: String) throws {
        let reason = try #require(BlockedReason.describe(raw))
        #expect(BlockedReason.all.contains(reason))
        let line = SyncStatusLine.make(SyncQueueStatus(blocked: 2, blockedError: raw), isOnline: true, isStuck: false, isRetrying: false, databaseBehind: false)
        for shown in [reason, line.text ?? "", line.accessibilityLabel ?? "", line.caption ?? "", line.retryTitle ?? ""] {
            for secret in Self.secrets {
                #expect(!shown.contains(secret), "\(shown) shows \(secret)")
            }
        }
    }

    /// The raw error stays in the queue: nothing on the line's path logs it, stores it
    /// elsewhere or hands it to the view.
    @Test func theLinesCodeNeitherLogsNorShowsTheRawError() throws {
        let core = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let ios = core.deletingLastPathComponent()
        let files = [
            core.appendingPathComponent("Sources/YidhanCore/Sync/SyncStatusLine.swift"),
            core.appendingPathComponent("Sources/YidhanStore/SyncStatusStore.swift"),
            core.appendingPathComponent("Sources/YidhanStore/SyncStatusModel.swift"),
            core.appendingPathComponent("Sources/YidhanStore/NoteSyncSession+BlockedChanges.swift"),
            ios.appendingPathComponent("Yidhan/Library/SyncStatusLineView.swift"),
        ]
        let banned = ["print(", "NSLog", "os_log", "Logger(", "UserDefaults", "UIPasteboard", "SentrySDK", "write(to"]
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for word in banned { #expect(!source.contains(word), "\(file.lastPathComponent) uses \(word)") }
        }
        let view = try String(contentsOf: files[4], encoding: .utf8)
        for word in ["blockedError", "lastError", "queue."] {
            #expect(!view.contains(word), "the view reads \(word)")
        }
    }

    @Test func noRecordedErrorGivesNoReason() {
        #expect(BlockedReason.describe(nil) == nil)
        #expect(BlockedReason.describe("") == nil)
        #expect(BlockedReason.describe("  \n") == nil)
        let line = SyncStatusLine.make(SyncQueueStatus(blocked: 1), isOnline: true, isStuck: false, isRetrying: false, databaseBehind: false)
        #expect(line.text == "1 change blocked and awaiting retry")
    }

    @Test func nothingQueuedAndOnlineShowsNothing() {
        let line = SyncStatusLine.make(SyncQueueStatus(), isOnline: true, isStuck: true, isRetrying: false, databaseBehind: false)
        #expect(line == .hidden)
        #expect(line.text == nil && line.retryTitle == nil && !line.offersRetry)
    }

    @Test func pendingThatIsNotStuckShowsNothing() {
        let line = SyncStatusLine.make(SyncQueueStatus(pending: 4), isOnline: true, isStuck: false, isRetrying: false, databaseBehind: false)
        #expect(line == .hidden)
    }

    @Test func heldForConflictAloneShowsNothing() {
        // The notes carry the conflict marker; the line does not count them.
        let line = SyncStatusLine.make(SyncQueueStatus(heldForConflict: 3), isOnline: true, isStuck: true, isRetrying: false, databaseBehind: false)
        #expect(line == .hidden)
    }

    @Test func offlineOffersNoRetry() {
        let line = SyncStatusLine.make(SyncQueueStatus(blocked: 1, blockedError: "[42501] x"), isOnline: false, isStuck: false, isRetrying: false, databaseBehind: false)
        #expect(!line.offersRetry)
        #expect(line.retryTitle == nil)
        #expect(line.caption == "Reconnect to retry")
    }

    @Test func aRetryRunningOffersNoSecondOne() {
        let line = SyncStatusLine.make(SyncQueueStatus(blocked: 1), isOnline: true, isStuck: false, isRetrying: true, databaseBehind: false)
        #expect(!line.offersRetry)
        #expect(line.retryTitle == "Retrying...")
    }

    @Test(arguments: [true, false])
    func aDatabaseBehindOffersNoRetryAndSaysWhy(online: Bool) {
        let line = SyncStatusLine.make(SyncQueueStatus(blocked: 2), isOnline: online, isStuck: false, isRetrying: false, databaseBehind: true)
        #expect(!line.offersRetry)
        #expect(line.retryTitle == nil)
        #expect(line.caption == "Retry waits for the database update.")
    }

    @Test func theLineNeverSaysSynced() {
        let queues = [
            SyncQueueStatus(), SyncQueueStatus(pending: 1), SyncQueueStatus(blocked: 1, blockedError: "[42501] x"),
            SyncQueueStatus(heldForConflict: 1), SyncQueueStatus(pending: 2, blocked: 3, heldForConflict: 1),
        ]
        for queue in queues {
            for online in [true, false] {
                for stuck in [true, false] {
                    for retrying in [true, false] {
                        for behind in [true, false] {
                            let line = SyncStatusLine.make(queue, isOnline: online, isStuck: stuck, isRetrying: retrying, databaseBehind: behind)
                            for shown in [line.text, line.accessibilityLabel, line.caption, line.retryTitle].compactMap({ $0 }) {
                                #expect(!shown.lowercased().contains("synced"), "\(shown)")
                                #expect(!shown.lowercased().contains("all changes"))
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func theStuckClockStopsWhenTheQueueEmpties() {
        var clock = PendingStuckClock()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!clock.observe(pending: 1, at: start).isStuck)
        #expect(clock.pendingSince == start)
        #expect(clock.observe(pending: 0, at: start.addingTimeInterval(20)).isStuck == false)
        #expect(clock.pendingSince == nil)
        // A new run of pending work starts a fresh 30 seconds.
        let again = start.addingTimeInterval(25)
        let first = clock.observe(pending: 2, at: again)
        #expect(!first.isStuck)
        #expect(first.recheckAt == again.addingTimeInterval(30))
        #expect(!clock.observe(pending: 2, at: again.addingTimeInterval(29.9)).isStuck)
    }
}

@Suite("Sync line: the web's words and rules")
struct SyncStatusLineTests {
    // `describeSyncFailure`, case by case.
    @Test(arguments: [
        ("[23503] insert or update on table \"note_tags\" violates foreign key constraint", BlockedReason.waitingForRelated),
        ("[42501] new row violates row-level security policy for table \"notes\"", BlockedReason.serverRefused),
        ("[23502] null value in column \"user_id\" violates not-null constraint", BlockedReason.serverRefused),
        ("[23514] new row violates check constraint \"chk_notes_e2ee_only\"", BlockedReason.missingEncryption),
        ("Refusing to store plaintext server note abc", BlockedReason.predatesEncryption),
        ("Created note abc did not appear on the server", BlockedReason.notConfirmed),
        (LocalNoteDatabaseStaleText.text, BlockedReason.unknown),
        ("Tag a waits: this device's write for tag b is blocked and may free the name", BlockedReason.waitingForTag),
        ("[PGRST204] Could not find the column", BlockedReason.unknown),
    ])
    func eachRecordedErrorGetsTheWebsSentence(raw: String, expected: String) {
        #expect(BlockedReason.describe(raw) == expected)
    }

    @Test func theWordsMatchTheWeb() {
        let blocked = SyncStatusLine.make(SyncQueueStatus(blocked: 2, blockedError: "[42501] x"), isOnline: true, isStuck: false, isRetrying: false, databaseBehind: false)
        #expect(blocked.text == "2 changes blocked: The server refused this change. It needs attention from the app owner.")
        #expect(blocked.accessibilityLabel == blocked.text)
        #expect(blocked.retryTitle == "Retry blocked changes")
        #expect(blocked.offersRetry)
        #expect(blocked.caption == nil)

        let one = SyncStatusLine.make(SyncQueueStatus(blocked: 1, blockedError: "[23503] x"), isOnline: true, isStuck: false, isRetrying: false, databaseBehind: false)
        #expect(one.text == "1 change blocked: Waiting for a related note to finish syncing.")

        let offline = SyncStatusLine.make(SyncQueueStatus(pending: 3), isOnline: false, isStuck: true, isRetrying: false, databaseBehind: false)
        #expect(offline == .offline)
        #expect(offline.text == "Offline")
        #expect(offline.accessibilityLabel == "Offline - changes saved locally")

        let pending = SyncStatusLine.make(SyncQueueStatus(pending: 1, heldForConflict: 4), isOnline: true, isStuck: true, isRetrying: false, databaseBehind: false)
        #expect(pending == .pending(count: 1))
        #expect(pending.text == "1 pending")
        #expect(pending.accessibilityLabel == "1 change pending sync")
    }

    @Test func blockedComesBeforeOfflineAndOfflineBeforePending() {
        let both = SyncQueueStatus(pending: 2, blocked: 1)
        if case .blocked = SyncStatusLine.make(both, isOnline: false, isStuck: true, isRetrying: false, databaseBehind: false) {} else {
            Issue.record("blocked did not come first")
        }
        #expect(SyncStatusLine.make(SyncQueueStatus(pending: 2), isOnline: false, isStuck: true, isRetrying: false, databaseBehind: false) == .offline)
        // Offline with nothing queued still says offline, as the web does.
        #expect(SyncStatusLine.make(SyncQueueStatus(), isOnline: false, isStuck: false, isRetrying: false, databaseBehind: false) == .offline)
    }

    @Test func pendingIsStuckAfterThirtySecondsWithoutABreak() {
        var clock = PendingStuckClock()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = clock.observe(pending: 1, at: start)
        #expect(!first.isStuck)
        #expect(first.recheckAt == start.addingTimeInterval(30))
        #expect(!clock.observe(pending: 3, at: start.addingTimeInterval(29)).isStuck)
        let late = clock.observe(pending: 3, at: start.addingTimeInterval(30))
        #expect(late.isStuck)
        #expect(late.recheckAt == nil)
    }
}

/// `LocalNoteDatabase.staleEntryMessage` lives in the store target; the text is copied
/// here so this core test does not link GRDB. The store test checks they match.
enum LocalNoteDatabaseStaleText {
    static let text = "Change has been pending for over 24 hours and now needs manual retry."
}
