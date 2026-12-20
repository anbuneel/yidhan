import Foundation
import Testing
@testable import YidhanCore

/// `linkify-vectors.json`: what linkifyjs returns for the same inputs
/// (`scripts/linkify-vectors.mjs`). Every input is synthetic.
private struct LinkifyVectors: Decodable {
    struct Token: Decodable, Equatable {
        let type: String
        let value: String
        let href: String
        let isLink: Bool
        let start: Int
        let end: Int
    }

    struct TokenizeCase: Decodable {
        let input: String
        let tokens: [Token]
    }

    struct FindCase: Decodable {
        let input: String
        let links: [Token]
    }

    let linkify: String
    let tlds: [String]
    let utlds: [String]
    let tokenize: [TokenizeCase]
    let find: [FindCase]

    static let shared: LinkifyVectors = {
        let url = Fixtures.directory.appendingPathComponent("linkify-vectors.json")
        do {
            return try JSONDecoder().decode(LinkifyVectors.self, from: Data(contentsOf: url))
        } catch {
            fatalError("linkify-vectors.json did not load: \(error)")
        }
    }()
}

private extension LinkifyVectors.Token {
    init(_ match: Linkify.Match) {
        self.init(
            type: match.type.rawValue,
            value: match.value,
            href: match.href,
            isLink: match.isLink,
            start: match.start,
            end: match.end
        )
    }
}

@Suite struct LinkifyTests {
    @Test func theVectorsAreForLinkify440() {
        #expect(LinkifyVectors.shared.linkify == "4.4.0")
    }

    @Test func topLevelDomainsDecodeAsLinkifyDecodesThem() {
        #expect(Linkify.tlds == LinkifyVectors.shared.tlds)
        #expect(Linkify.utlds == LinkifyVectors.shared.utlds)
    }

    @Test func tokenizeMatchesEveryVector() {
        let cases = LinkifyVectors.shared.tokenize
        #expect(cases.count > 500)
        for vector in cases {
            let actual = Linkify.tokenize(vector.input).map(LinkifyVectors.Token.init)
            #expect(actual == vector.tokens, "tokenize \(String(reflecting: vector.input))")
        }
    }

    @Test func findMatchesEveryVector() {
        let cases = LinkifyVectors.shared.find
        #expect(cases.count > 500)
        for vector in cases {
            let actual = Linkify.find(vector.input).map(LinkifyVectors.Token.init)
            #expect(actual == vector.links, "find \(String(reflecting: vector.input))")
        }
    }

    @Test func defaultProtocolPrefixesOnlyURLsWithoutAScheme() {
        let links = Linkify.find("example.com https://example.org user@example.net", defaultProtocol: "https")
        #expect(links.map(\.href) == ["https://example.com", "https://example.org", "mailto:user@example.net"])
    }

    @Test func offsetsCountUTF16UnitsAsJavaScriptDoes() {
        // The emoji is two UTF-16 units, so the link starts at 3, not 2.
        let links = Linkify.find("😀 example.com")
        #expect(links.map(\.start) == [3])
        #expect(links.map(\.end) == [14])
    }
}
