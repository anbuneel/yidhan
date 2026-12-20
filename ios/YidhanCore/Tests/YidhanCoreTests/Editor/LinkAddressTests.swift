import Foundation
import Testing
@testable import YidhanCore

/// The Link sheet's address check against what the web's popover stores for the same
/// input (`parseLinkAddress` in `src/editor/linkAddress.ts`, run by
/// `scripts/note-html-corpus.mjs`). iOS refuses a few addresses the web accepts; each is
/// listed here with why.
@Suite struct LinkAddressTests {
    /// Addresses the web accepts and iOS refuses on purpose: a non-ASCII host would need
    /// IDNA, an IPv6 host the full host parser, and `mailto:/x` or `tel://x` the parser for
    /// a path or host after a scheme with no authority. All are rare in a note, and the
    /// writer can paste the address as text instead.
    static func isKnownRefusal(_ input: String) -> Bool {
        let trimmed = LinkHref.javaScriptTrimmed(input).lowercased()
        let afterScheme = trimmed.drop { $0 != ":" }.dropFirst().drop { $0 == "/" || $0 == "\\" }
        let host = afterScheme.prefix { !"/\\?#".contains($0) }
        if (trimmed.hasPrefix("mailto:/") || trimmed.hasPrefix("tel:/")) { return true }
        return host.contains("[") || host.unicodeScalars.contains { !$0.isASCII }
            || (host.contains("%") && trimmed.hasPrefix("http"))
    }

    @Test func thereAreVectors() {
        #expect(WebNoteCorpus.loaded.linkAddresses.count > 100)
    }

    @Test(arguments: WebNoteCorpus.loaded.linkAddresses.map { [$0.input, $0.address ?? "<refused>"] })
    func theSheetStoresWhatThePopoverStores(vector: [String]) {
        let input = vector[0]
        let web: String? = vector[1] == "<refused>" ? nil : vector[1]
        let parsed = LinkAddress.parse(input)
        if let web, parsed == nil, Self.isKnownRefusal(input) { return }
        #expect(parsed == web, "\(input.debugDescription)")
        // What the sheet stores, the gate opens again.
        if let parsed { #expect(LinkHref.isKeptByWeb(parsed), "\(parsed)") }
    }

    @Test func theRefusalSaysWhatTheWebSays() {
        #expect(LinkAddress.refusal == "Enter a full web address, email link, or phone link.")
    }
}
