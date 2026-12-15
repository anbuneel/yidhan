import Foundation

/// The test account this build may edit with, from build configuration.
///
/// Before the editing switch was on, editing was on only for this one account, so that
/// no early build left queued edits on a real account. With the switch on, every
/// signed-in account edits and this setting changes nothing. It stays so the switch can
/// be turned off again without rebuilding the test-account path. Its user id comes from
/// the build setting `YIDHAN_TEST_ACCOUNT_USER_ID`, set in the gitignored
/// `ios/Config/Local.xcconfig` and read through the app's Info.plist. It is empty in the
/// committed config and in CI. It never comes from the server.
public struct TestAccountSetting: Equatable, Sendable {
    /// The Info.plist key the build setting is copied into.
    public static let infoDictionaryKey = "YidhanTestAccountUserId"

    /// Nil when no test account is set, or the value is not a UUID.
    public let userId: LowercaseUUID?

    /// Tests only: the editing switch as this setting reads it. Always nil in the app,
    /// which then reads `EditingPermission.realAccountsMayEdit`. Internal, so only a
    /// `@testable` import can set it: the tests use it to check that every guard still
    /// refuses with the switch off.
    let realAccountsMayEditForTests: Bool?

    /// No test account.
    public static let none = TestAccountSetting(userId: nil)

    public init(userId: LowercaseUUID?) {
        self.userId = userId
        realAccountsMayEditForTests = nil
    }

    /// Tests only. See `realAccountsMayEditForTests`.
    init(userId: LowercaseUUID?, realAccountsMayEdit: Bool) {
        self.userId = userId
        realAccountsMayEditForTests = realAccountsMayEdit
    }

    /// Tests only: this setting, with the editing switch read as off.
    var withSwitchOff: TestAccountSetting {
        TestAccountSetting(userId: userId, realAccountsMayEdit: false)
    }

    /// Reads the setting from the app's Info.plist. A missing key, an empty value, an
    /// unexpanded `$(…)` and anything that is not a UUID all mean "no test account".
    public init(infoDictionary: [String: Any]?) {
        let raw = (infoDictionary?[Self.infoDictionaryKey] as? String) ?? ""
        self.init(userId: LowercaseUUID(raw.trimmingCharacters(in: .whitespaces)))
    }
}

/// Whether a signed-in user may edit notes in this build.
///
/// This is the one check. The UI calls it to choose between the editor and the reader,
/// and the local store calls it again before every write, so a UI bug cannot write. The
/// sync wiring (168-5) asks it before it builds anything. With it on, a signed-in account
/// gets a local database, the first full pull into it, the queue and uploader, realtime,
/// kept drafts, Letters and the note actions. With it off, an account gets none of these
/// and its library is the read-only pull.
///
/// With no signed-in user it is always off.
public enum EditingPermission {
    /// **The editing switch.** On: every signed-in account edits and syncs. Turned on by
    /// the owner's decision on 2026-12-14, with the remaining cases of the two-device test
    /// in `docs/setup/ios-build.md` still owed (see `DECISIONS.md`, 2026-12-14).
    /// `EditingSwitchTests` pins the value, so turning
    /// it off again is a deliberate change to that test too.
    public static let realAccountsMayEdit = true

    /// False with no user. True for any signed-in user while the switch is on. With the
    /// switch off, true only when a test account is configured and `userId` is that
    /// account.
    public static func allowsEditing(userId: LowercaseUUID?, testAccount: TestAccountSetting) -> Bool {
        guard let userId else { return false }
        if testAccount.realAccountsMayEditForTests ?? realAccountsMayEdit { return true }
        guard let testUserId = testAccount.userId else { return false }
        return userId == testUserId
    }
}
