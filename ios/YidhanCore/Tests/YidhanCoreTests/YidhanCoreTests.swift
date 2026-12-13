import Testing
@testable import YidhanCore

@Test func bundleIdentifierMatchesTheApp() {
    #expect(YidhanCore.bundleIdentifier == "com.yidhan.deliberately-broken")
}
