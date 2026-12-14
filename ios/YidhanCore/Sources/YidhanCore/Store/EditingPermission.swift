import Foundation

/// The test account this build may edit with, from build configuration.
///
/// Until milestone 168 adds the uploader, nothing drains the sync queue. So that no early
/// build leaves queued edits on a real account for a later uploader to send, editing is
/// on only for one test account. Its user id comes from the build setting
/// `YIDHAN_TEST_ACCOUNT_USER_ID`, set in the gitignored `ios/Config/Local.xcconfig` and
/// read through the app's Info.plist. It is empty in the committed config and in CI.
/// It never comes from the server.
public struct TestAccountSetting: Equatable, Sendable {
    /// The Info.plist key the build setting is copied into.
    public static let infoDictionaryKey = "YidhanTestAccountUserId"

    /// Nil when no test account is set, or the value is not a UUID. Then editing is off
    /// for everyone.
    public let userId: LowercaseUUID?

    /// No test account: editing is off for every account.
    public static let none = TestAccountSetting(userId: nil)

    public init(userId: LowercaseUUID?) {
        self.userId = userId
    }

    /// Reads the setting from the app's Info.plist. A missing key, an empty value, an
    /// unexpanded `$(…)` and anything that is not a UUID all mean "no test account".
    public init(infoDictionary: [String: Any]?) {
        let raw = (infoDictionary?[Self.infoDictionaryKey] as? String) ?? ""
        userId = LowercaseUUID(raw.trimmingCharacters(in: .whitespaces))
    }
}

/// Whether a signed-in user may edit notes in this build.
///
/// This is the one check. The UI calls it to choose between the editor and the reader,
/// and the local store calls it again before every write, so a UI bug cannot write. The
/// sync wiring (168-5) asks it before it builds anything: with it off, an account gets
/// no local database, no queue, no sync engine, no realtime and no server write, and
/// its library is the read-only pull.
public enum EditingPermission {
    /// **The editing switch.** Off: only the configured test account edits and syncs.
    /// The owner turns it on, in its own commit, after the two-device test in
    /// `docs/setup/ios-build.md` passes. `EditingSwitchTests` fails until it is updated
    /// in the same change, on purpose.
    public static let realAccountsMayEdit = false

    /// True only when a test account is configured and `userId` is that account, or, once
    /// the switch is on, for any signed-in user.
    public static func allowsEditing(userId: LowercaseUUID?, testAccount: TestAccountSetting) -> Bool {
        guard let userId else { return false }
        if realAccountsMayEdit { return true }
        guard let testUserId = testAccount.userId else { return false }
        return userId == testUserId
    }
}
