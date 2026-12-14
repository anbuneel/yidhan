import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// Changing a live letter's expiry, where it should fire. The request is the web's
// `updateNoteShareExpiration`, plus two filters, pinned.

@MainActor
@Suite("Letter expiry: change a live letter's expiry", .serialized)
struct LetterExpiryTests {
    @Test func theRequestIsTheWebsUpdateNamingTheTokenAndALiveRow() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let now = Date()
        let model = try harness.letterModel(noteId, now: { now })
        await model.load()
        await model.create()
        let shown = try ShownLink(try #require(model.link))
        harness.fake.clearLog()
        await model.changeExpiry(to: .oneDay)

        let nowText = VaultTime.isoString(now)
        var names = [noteId.value: "N", shown.token.value: "T"]
        names[nowText.replacingOccurrences(of: ":", with: "%3A")] = "NOW"
        #expect(harness.fake.violations.isEmpty, "\(harness.fake.violations)")
        #expect(harness.shareRequests.map { $0.line(names) } == [
            "PATCH note_shares?note_id=eq.N&revoked_at=is.null&share_token=eq.T&expires_at=gt.NOW&select=* Prefer:return=representation Accept:object {expires_at}",
        ], "no read-back: the reply is the row")
        #expect(harness.shareWrites.first?.bodyObject?["expires_at"] as? String == LetterExpiry.oneDay.expiresAt(from: now))
    }

    @Test(arguments: LetterExpiry.allCases)
    func eachChoiceSetsTheExpiryAndTheSheetShowsTheServersValue(_ wanted: LetterExpiry) async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        // The server's clock a second ahead, so a 30-day expiry made from the phone's
        // clock a moment earlier is not at the cap.
        harness.fake.shares.serverNow = { Date().addingTimeInterval(1) }
        let model = try harness.letterModel(noteId)
        model.expiry = wanted == .sevenDays ? .oneDay : .sevenDays
        await model.load()
        await model.create()
        await model.changeExpiry(to: wanted)
        #expect(model.problem == nil)
        #expect(model.phase == .ready)
        #expect(model.expiry == wanted)
        let stored = try #require(harness.fake.shares.row(noteId: noteId.value))
        #expect(model.row?.expiresAt == stored.expiresAt, "the row shown is the one the server holds")
        let ends = Date(timeIntervalSince1970: TimeInterval(try #require(ServerTimestamp.milliseconds(stored.expiresAt))) / 1000)
        #expect(model.state() == .live(ends: ends))
        #expect(model.notice == .created, "the notice to copy the link stays")
    }

    /// The phone's clock runs two hours slow. The expiry sent is from the phone's clock,
    /// as on the web; the expiry shown is the one the reply holds.
    @Test func theExpiryShownIsTheReplysEvenWhenTheClockIsSlow() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let phone = Date().addingTimeInterval(-2 * 3600)
        let model = try harness.letterModel(noteId, now: { phone })
        await model.load()
        await model.create()
        await model.changeExpiry(to: .thirtyDays)
        #expect(model.problem == nil)
        let stored = try #require(harness.fake.shares.row(noteId: noteId.value))
        #expect(model.row?.expiresAt == stored.expiresAt)
        #expect(stored.expiresAt == LetterExpiry.thirtyDays.expiresAt(from: phone))
    }

    @Test func aSheetWithNoLinkChangesTheLiveLettersExpiryToo() async throws {
        let harness = try await HostHarness()
        let noteId = try await harness.syncedNoteWithTags()
        let link = try await harness.liveLetter(noteId)
        let model = try harness.letterModel(noteId)
        await model.load()
        #expect(model.link == nil)
        #expect(model.expiry == .sevenDays, "the web's choice for the days left")
        #expect(model.mayChangeExpiry)
        await model.changeExpiry(to: .oneDay)
        #expect(model.problem == nil)
        #expect(model.expiry == .oneDay)
        #expect(model.link == nil, "no link appears: the key is not here")
        // The link made before still opens.
        let shown = try ShownLink(link)
        #expect(harness.fake.shares.fetchShared(token: shown.token.value, noteDeleted: { _ in false }) != nil)
        // Make a new link then uses the chosen expiry.
        harness.fake.clearLog()
        let now = Date()
        await model.create()
        let sent = try #require(harness.shareWrites.first?.bodyObject?["expires_at"] as? String)
        let days = (Double(try #require(ServerTimestamp.milliseconds(sent))) / 1000 - now.timeIntervalSince1970) / 86_400
        #expect(abs(days - 1) < 0.01)
    }

    @Test func theWordsAreTheWebs() {
        #expect(LetterCopy.liveExpiresIn == "Expires in")
        #expect(LetterCopy.problem(.couldNotChangeExpiry) == "Failed to update expiration.")
        #expect(LetterExpiry.allCases.map(LetterCopy.days) == ["1 day", "7 days", "30 days"])
    }
}
