import Foundation
import Testing

/// The root view's privacy cover does not reach a sheet: iOS draws the sheet above it, so
/// the App Switcher would show what the sheet shows. Every sheet and full-screen cover in
/// the app needs its own, either where it is presented or in the body of the view it shows.
@Suite("Privacy cover: every sheet has one")
struct PrivacyCoverSourceTests {
    static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Yidhan")

    static func sources() throws -> [(name: String, text: String)] {
        let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        return try files
            .filter { $0.pathExtension == "swift" && !$0.pathComponents.contains("Debug") }
            .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
    }

    /// The text of the first `{ ... }` block in `text`.
    static func block(in text: Substring) -> Substring? {
        guard let open = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        for index in text[open...].indices {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" {
                depth -= 1
                if depth == 0 { return text[open...index] }
            }
        }
        return nil
    }

    /// What follows a call's arguments, from the `(` that opens them.
    static func afterArguments(_ text: Substring) -> Substring {
        var depth = 0
        for index in text.indices {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" {
                depth -= 1
                if depth == 0 { return text[text.index(after: index)...] }
            }
        }
        return text[text.endIndex...]
    }

    @Test func everySheetHidesItsContentInTheAppSwitcher() throws {
        let sources = try Self.sources()
        let all = sources.map(\.text).joined(separator: "\n")
        var found = 0
        for (name, text) in sources {
            for call in [".sheet(", ".fullScreenCover("] {
                var rest = text[...]
                while let match = rest.range(of: call) {
                    found += 1
                    let from = text[text.index(before: match.upperBound)...]
                    let content = try #require(Self.block(in: Self.afterArguments(from)), "\(name): no content found")
                    // Worked out first, so a failure does not print every source file.
                    let covered = Self.isCovered(content, in: all)
                    #expect(covered, "\(name): \(content.prefix(120))")
                    rest = text[match.upperBound...]
                }
            }
        }
        #expect(found >= 12)
    }

    static func isCovered(_ content: Substring, in all: String) -> Bool {
        if content.contains(".privacyCover()") { return true }
        // Or in the body of a view it shows.
        let views = content.matches(of: /\b([A-Z][A-Za-z]+(?:Sheet|Screen))\(/).map { String($0.1) }
        return views.contains { view in
            guard let start = all.range(of: "struct \(view): View"), let body = block(in: all[start.upperBound...]) else { return false }
            return body.contains(".privacyCover()")
        }
    }
}
