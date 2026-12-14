import Foundation
import Testing
@testable import YidhanCore

@Suite("Export: Library JSON v1") struct LibraryExportTests {
    /// The whole file, as `JSON.stringify(data, null, 2)` writes it for the same notes.
    @Test func smallExportIsTheWebsBytes() throws {
        let export = try ExportKit.export([
            ExportKit.note(1, title: "Groceries", content: "<p>Milk</p>", pinned: true, tags: [ExportKit.tag("t2", "home"), ExportKit.tag("t1", "errands", color: "gold")]),
            ExportKit.note(2, title: "", content: ""),
        ])
        let expected = """
        {
          "version": 1,
          "exportedAt": "2026-12-13T09:30:00.000Z",
          "notes": [
            {
              "title": "Groceries",
              "content": "<p>Milk</p>",
              "tags": [
                "home",
                "errands"
              ],
              "pinned": true,
              "createdAt": "2026-11-30T00:53:20.250Z",
              "updatedAt": "2026-12-05T19:46:40.500Z"
            },
            {
              "title": "",
              "content": "",
              "tags": [],
              "pinned": false,
              "createdAt": "2026-11-30T00:53:20.250Z",
              "updatedAt": "2026-12-05T19:46:40.500Z"
            }
          ],
          "tags": [
            {
              "name": "errands",
              "color": "gold"
            },
            {
              "name": "home",
              "color": "sage"
            }
          ]
        }
        """
        #expect(export.files.count == 1)
        #expect(ExportKit.text(export.files[0]) == expected)
        #expect(export.files[0].name == "yidhan-backup-2026-12-13-093000.json")
        #expect(export.noteCount == 2)
        #expect(export.lockedCount == 0)
    }

    @Test func noTagsIsAnEmptyList() throws {
        let export = try ExportKit.export([ExportKit.note(1, title: "a", content: "<p>b</p>")])
        #expect(ExportKit.text(export.files[0]).hasSuffix("\n  ],\n  \"tags\": []\n}"))
    }

    @Test func aTagWithNoColourIsWrittenAsStone() throws {
        let export = try ExportKit.export([ExportKit.note(1, tags: [ExportKit.tag("t", "plain", color: nil)])])
        let tags = try #require(try ExportKit.object(export.files[0])["tags"] as? [[String: String]])
        #expect(tags == [["name": "plain", "color": "stone"]])
    }

    @Test func aTagOnTwoNotesIsListedOnce() throws {
        let shared = ExportKit.tag("t", "shared")
        let export = try ExportKit.export([ExportKit.note(1, tags: [shared]), ExportKit.note(2, tags: [shared])])
        let tags = try #require(try ExportKit.object(export.files[0])["tags"] as? [[String: String]])
        #expect(tags.count == 1)
    }

    /// The escapes `JSON.stringify` makes, and the characters it leaves alone.
    @Test func stringsAreEscapedAsJSONStringifyDoes() {
        let cases: [(String, String)] = [
            ("\"", #""\"""#),
            ("\\", #""\\""#),
            ("/", #""/""#),
            ("\u{08}\u{09}\u{0A}\u{0C}\u{0D}", #""\b\t\n\f\r""#),
            ("\u{00}\u{01}\u{0B}\u{1F}", #""\u0000\u0001\u000b\u001f""#),
            ("\u{7F}", "\"\u{7F}\""),
            ("\u{2028}\u{2029}", "\"\u{2028}\u{2029}\""),
            ("<script>&amp;</script>", #""<script>&amp;</script>""#),
            ("caf\u{E9} cafe\u{301}", "\"caf\u{E9} cafe\u{301}\""),
            ("\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\"\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\""),
        ]
        for (input, expected) in cases {
            #expect(WebJSON.string(input) == Array(expected.utf8), "\(input.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    @Test func composedAndDecomposedTextKeepTheirBytes() throws {
        let export = try ExportKit.export([ExportKit.note(1, title: "caf\u{E9}", content: "<p>cafe\u{301}</p>")])
        let text = ExportKit.text(export.files[0])
        #expect(text.utf8.contains(0xCC)) // U+0301 is CC 81 in UTF-8
        #expect(Array(text.utf8).windows(of: [0x63, 0x61, 0x66, 0xC3, 0xA9]))
        #expect(Array(text.utf8).windows(of: [0x63, 0x61, 0x66, 0x65, 0xCC, 0x81]))
    }

    /// `toISOString()` for dates the JavaScript engine gives these strings.
    @Test func timestampsAreToISOString() {
        #expect(WebTimestamp.string(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00.000Z")
        #expect(WebTimestamp.string(Date(timeIntervalSince1970: -0.001)) == "1969-12-31T23:59:59.999Z")
        #expect(WebTimestamp.string(Date(timeIntervalSince1970: 951_782_400)) == "2000-02-29T00:00:00.000Z")
        #expect(WebTimestamp.string(Date(timeIntervalSince1970: 1_702_461_600.123)) == "2023-12-13T10:00:00.123Z")
        #expect(WebTimestamp.string(Date(timeIntervalSince1970: 1_702_461_600.9999)) == "2023-12-13T10:00:00.999Z")
        #expect(WebTimestamp.string(Date(timeIntervalSince1970: 253_402_300_799.999)) == "9999-12-31T23:59:59.999Z")
    }

    /// A server timestamp keeps its milliseconds, cut as `new Date(…)` cuts them.
    @Test func serverTimestampsKeepTheirMilliseconds() throws {
        let parsed = try #require(LibraryTime.parse("2026-12-13T09:00:00.123456+00:00"))
        #expect(WebTimestamp.string(parsed) == "2026-12-13T09:00:00.123Z")
        let whole = try #require(LibraryTime.parse("2026-12-13T09:00:00+00:00"))
        #expect(WebTimestamp.string(whole) == "2026-12-13T09:00:00.000Z")
    }

    @Test func aMissingDateTakesTheOther() throws {
        let created = Date(timeIntervalSince1970: 1_796_000_000)
        let export = try ExportKit.export([
            ExportKit.note(1, created: created, updated: nil),
            ExportKit.note(2, created: nil, updated: created),
            ExportKit.note(3, created: nil, updated: nil),
        ])
        let notes = try ExportKit.notes(export.files[0])
        #expect(notes[0]["updatedAt"] as? String == "2026-11-30T00:53:20.000Z")
        #expect(notes[1]["createdAt"] as? String == "2026-11-30T00:53:20.000Z")
        #expect(notes[2]["createdAt"] as? String == "2026-12-13T09:30:00.000Z")
        #expect(notes[2]["updatedAt"] as? String == "2026-12-13T09:30:00.000Z")
    }

    @Test func theFileNameUsesLocalTime() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        #expect(LibraryExporter.fileBaseName(ExportKit.exportedAt, timeZone: tokyo) == "yidhan-backup-2026-12-13-183000")
    }

    // MARK: Limits

    @Test func exactlyAThousandNotesIsOneFile() throws {
        let export = try ExportKit.export(ExportKit.many(1000))
        #expect(export.files.count == 1)
        #expect(export.files[0].noteCount == 1000)
        #expect(try ExportKit.notes(export.files[0]).count == 1000)
    }

    @Test func aThousandAndOneNotesSplitInTwo() throws {
        let export = try ExportKit.export(ExportKit.many(1001))
        #expect(export.files.map(\.noteCount) == [1000, 1])
        #expect(export.files.map(\.name) == ["yidhan-backup-2026-12-13-093000-part-1-of-2.json", "yidhan-backup-2026-12-13-093000-part-2-of-2.json"])
        let titles = try export.files.flatMap { try ExportKit.notes($0).map { $0["title"] as? String } }
        #expect(titles == ExportKit.many(1001).map(\.title))
        #expect(export.noteCount == 1001)
    }

    @Test func exactlyTenMebibytesIsOneFile() throws {
        let limit = LibraryExporter.Limits.web.maxBytes
        let export = try ExportKit.export(try ExportKit.notes(exportingTo: limit))
        #expect(export.files.count == 1)
        #expect(export.files[0].data.count == limit)
        #expect(export.oversizedCount == 0)
    }

    @Test func oneByteOverTenMebibytesSplitsAndEveryPartFits() throws {
        let limit = LibraryExporter.Limits.web.maxBytes
        let notes = try ExportKit.notes(exportingTo: limit + 1)
        let export = try ExportKit.export(notes)
        #expect(export.files.count == 2)
        #expect(export.files.allSatisfy { $0.data.count <= limit && !$0.isOverSizeLimit })
        #expect(export.files.map(\.noteCount) == [3, 1])
        // Every part carries the tags, so it imports alone.
        for file in export.files {
            #expect((try ExportKit.object(file)["tags"] as? [[String: String]])?.count == 1)
        }
    }

    @Test func theSizeSumMatchesTheWrittenFile() throws {
        for count in [1, 2, 7] {
            let export = try ExportKit.export(ExportKit.many(count))
            let notes = ExportKit.many(count).map { LibraryExporter.noteChunk($0, exportedAt: "x") }
            let head = Array("{\n  \"version\": 1,\n  \"exportedAt\": \"2026-12-13T09:30:00.000Z\",\n  \"notes\": ".utf8)
            let tail = Array(",\n  \"tags\": []\n}".utf8)
            #expect(LibraryExporter.fileSize(head: head, tail: tail, noteBytes: notes.reduce(0) { $0 + $1.count }, noteCount: count) == export.files[0].data.count)
        }
    }

    @Test func aNoteTooLargeForAnyFileGoesAloneAndIsCounted() throws {
        let limits = LibraryExporter.Limits(maxNotes: 1000, maxBytes: 2000)
        let export = try ExportKit.export([
            ExportKit.note(1, title: "small", content: "<p>a</p>"),
            ExportKit.note(2, title: "huge", content: "<p>" + ExportKit.filler(5000) + "</p>"),
            ExportKit.note(3, title: "small too", content: "<p>b</p>"),
        ], limits: limits)
        #expect(export.files.map(\.noteCount) == [1, 1, 1])
        #expect(export.files.map(\.isOverSizeLimit) == [false, true, false])
        #expect(export.oversizedCount == 1)
        #expect(export.noteCount == 3)
    }

    @Test func manySmallPartsAllStayInsideTheLimits() throws {
        let limits = LibraryExporter.Limits(maxNotes: 7, maxBytes: 1500)
        let notes = ExportKit.many(60)
        let export = try ExportKit.export(notes, limits: limits)
        #expect(export.files.count > 1)
        #expect(export.files.allSatisfy { $0.noteCount <= 7 && $0.data.count <= 1500 })
        #expect(export.files.reduce(0) { $0 + $1.noteCount } == 60)
        #expect(export.files.last?.name.hasSuffix("-of-\(export.files.count).json") == true)
    }

    @Test func cancelledExportThrowsAndReturnsNothing() {
        var checks = 0
        #expect(throws: CancellationError.self) {
            _ = try LibraryExporter.export(ExportKit.many(50), exportedAt: ExportKit.exportedAt, isCancelled: {
                checks += 1
                return checks > 3
            })
        }
    }
}

extension Array where Element == UInt8 {
    func windows(of needle: [UInt8]) -> Bool {
        guard needle.count <= count else { return false }
        for start in 0...(count - needle.count) where self[start..<(start + needle.count)].elementsEqual(needle) {
            return true
        }
        return false
    }
}
