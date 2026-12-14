// `UnlockTiming` exists in debug builds only, so this test does too.
#if DEBUG
import Foundation
import Testing
@testable import YidhanCore

/// Prints how long an unlock takes where the tests run (`UnlockTiming`). On a Mac it is
/// a reference point; the number milestone 165 asks for comes from the owner's oldest
/// supported iPhone. Look for the `UNLOCK-TIMING` lines in the log.
///
/// The assertion is loose on purpose. It catches a derivation that is not running at
/// all, or one that runs a thousand times too long, not a slow machine. This test reads
/// no fixture file, so it also runs on a phone.
@Suite("Unlock timing")
struct UnlockTimingTests {
    @Test func argon2idUnlockTimeForTheAccountParameters() throws {
        let report = try UnlockTiming.measure()
        for line in report.lines { print(line) }
        let figures = [
            report.oneDerivationMilliseconds,
            report.vaultUnlockMilliseconds,
            report.legacyUnlockMilliseconds,
            report.wrongPassphraseMilliseconds,
        ]
        for value in figures {
            #expect(value >= 1, "an Argon2id run over 64 MiB cannot take under a millisecond")
            #expect(value < 30_000)
        }
        // No comparison between the figures: medians taken at different moments swap
        // order on a busy machine. That a wrong passphrase also tries the legacy path is
        // covered by the unlock tests.
    }
}
#endif
