import Foundation
import Observation

/// The theme. The web offers two, Light and Dark (`useAppTheme.ts`). Until one is
/// chosen the web follows the device's appearance; so does the phone (`AppSettings.theme`
/// is nil).
public enum ThemeChoice: String, CaseIterable, Sendable {
    case light, dark

    public var label: String {
        switch self {
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// Text size for reading, on top of Dynamic Type. The web's three steps and scales
/// (`src/editor/textSize.ts`; `--reading-scale` in `src/index.css`).
public enum TextSizeChoice: String, CaseIterable, Sendable {
    case small
    case `default`
    case large

    public var label: String {
        switch self {
        case .small: "Small"
        case .default: "Default"
        case .large: "Large"
        }
    }

    public var scale: Double {
        switch self {
        case .small: 0.9
        case .default: 1
        case .large: 1.15
        }
    }
}

/// How long the app may stay in the background before the notes lock. The web's
/// choices, "Off", "15 minutes" and "1 hour" (`VALID_AUTO_LOCK` in `useVaultSettings.ts`,
/// stored as minutes). On the web the clock is idle time; on the phone it is time in the
/// background.
public enum AutoLockChoice: Int, CaseIterable, Sendable {
    case off = 0
    case fifteenMinutes = 15
    case oneHour = 60

    /// The web's default for a new account: the "My device" preset, 1 hour
    /// (`securityPresets.ts`). Also the answer for a stored value that is not a choice.
    public static let `default` = AutoLockChoice.oneHour

    public var label: String {
        switch self {
        case .off: "Off"
        case .fifteenMinutes: "15 minutes"
        case .oneHour: "1 hour"
        }
    }

    /// Nil when auto-lock is off.
    public var duration: Duration? {
        self == .off ? nil : .seconds(rawValue * 60)
    }
}

/// How the library shows its notes: cards, or one line per note. The web's choice and
/// labels (`src/utils/libraryView.ts`). Display only: chapters and order do not change.
public enum LibraryViewChoice: String, CaseIterable, Sendable {
    case cards, list

    /// Cards, as on the web. Also the answer for a stored value that is not a choice.
    public static let `default` = LibraryViewChoice.cards

    public var label: String {
        switch self {
        case .cards: "Cards"
        case .list: "List"
        }
    }
}

/// The words of the settings screen. Labels and hints are the web's (`SettingsModal.tsx`,
/// `EditorSettings.tsx`) where the phone has the same setting.
public enum SettingsCopy {
    public static let title = "Settings"
    public static let done = "Done"
    public static let appearance = "Appearance"
    public static let theme = "Theme"
    public static let textSize = "Text size"
    public static let textSizeHint = "For reading notes. It adds to the text size set for your iPhone."
    public static let onThisDevice = "On this device"
    public static let autoLock = "Lock after idle"
    public static let autoLockHint = "Locks your notes when Yidhan has been in the background this long. You’ll need your passphrase to open them again."
    public static let deviceHint = "These settings apply on this device."
    public static let yourNotes = "Your notes"
    public static let about = "About"
    public static let version = "Version"
    public static let privacyPolicy = "Privacy policy"
    /// Opens in the browser. The app itself never requests it.
    public static let privacyPolicyURL = URL(string: "https://yidhan.vercel.app/privacy")!

    /// "0.1.0 (1)".
    public static func versionText(short: String?, build: String?) -> String {
        switch (short, build) {
        case let (short?, build?): "\(short) (\(build))"
        case let (short?, nil): short
        case let (nil, build?): "(\(build))"
        case (nil, nil): "Unknown"
        }
    }
}

/// The settings, kept in `UserDefaults`. They hold no secret and no note content.
///
/// The keys and values are the web's `localStorage` ones, and they last the way the
/// web's do: sign-out, lock and a new sign-in clear none of them.
///
/// - Theme: `yidhan-theme`, `light` or `dark`, for the whole device (`useAppTheme.ts`).
/// - Text size: `yidhan:editor:text-size`, `small`, `default` or `large`, for the whole
///   device (`textSize.ts`).
/// - Auto-lock: `yidhan-<userId>-vault-auto-lock-minutes`, `0`, `15` or `60`, per account
///   (`useVaultSettings.ts`). Signed out there is no account, so the default applies.
/// - Library view: `yidhan-<userId>-library-view`, `cards` or `list`, per account
///   (`useLibraryArrangement.ts`). Signed out, cards.
///
/// A stored value that is not one of the choices, from a newer version or damaged, reads
/// as the default. For auto-lock that is 1 hour, never Off: only choosing Off turns it
/// off. (The web reads a bad value as Off; the phone does not loosen on bad data.)
@MainActor
@Observable
public final class AppSettings {
    static let themeKey = "yidhan-theme"
    static let textSizeKey = "yidhan:editor:text-size"

    static func autoLockKey(for userId: LowercaseUUID) -> String {
        "yidhan-\(userId.value)-vault-auto-lock-minutes"
    }

    static func libraryViewKey(for userId: LowercaseUUID) -> String {
        "yidhan-\(userId.value)-library-view"
    }

    /// The web's key (`src/utils/recoveryReminder.ts`).
    static func recoveryReminderKey(for userId: LowercaseUUID) -> String {
        "yidhan-\(userId.value)-recovery-reminder"
    }

    /// Nil until a theme is chosen: the device's appearance applies.
    public private(set) var theme: ThemeChoice?
    public private(set) var textSize: TextSizeChoice
    /// Bumped on each auto-lock change, so views reading `autoLock(for:)` update.
    private var autoLockRevision = 0
    /// Bumped on each library view change, so views reading `libraryView(for:)` update.
    private var libraryViewRevision = 0
    /// Bumped on "Not now", so the library's reminder goes.
    private var recoveryReminderRevision = 0

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = (defaults.object(forKey: Self.themeKey) as? String).flatMap(ThemeChoice.init(rawValue:))
        textSize = (defaults.object(forKey: Self.textSizeKey) as? String).flatMap(TextSizeChoice.init(rawValue:)) ?? .default
    }

    public func setTheme(_ choice: ThemeChoice) {
        theme = choice
        defaults.set(choice.rawValue, forKey: Self.themeKey)
    }

    public func setTextSize(_ choice: TextSizeChoice) {
        textSize = choice
        defaults.set(choice.rawValue, forKey: Self.textSizeKey)
    }

    /// The auto-lock choice for an account. Nil (signed out) is the default.
    public func autoLock(for userId: LowercaseUUID?) -> AutoLockChoice {
        _ = autoLockRevision
        guard let userId else { return .default }
        guard let text = defaults.object(forKey: Self.autoLockKey(for: userId)) as? String,
              let minutes = Int(text),
              let choice = AutoLockChoice(rawValue: minutes)
        else { return .default }
        return choice
    }

    /// Stores the choice. It does not lock now; the session reads it the next time the
    /// app goes to the background.
    public func setAutoLock(_ choice: AutoLockChoice, for userId: LowercaseUUID) {
        defaults.set(String(choice.rawValue), forKey: Self.autoLockKey(for: userId))
        autoLockRevision += 1
    }

    /// The library view for an account. Nil (signed out) is the default.
    public func libraryView(for userId: LowercaseUUID?) -> LibraryViewChoice {
        _ = libraryViewRevision
        guard let userId,
              let text = defaults.object(forKey: Self.libraryViewKey(for: userId)) as? String,
              let choice = LibraryViewChoice(rawValue: text)
        else { return .default }
        return choice
    }

    public func setLibraryView(_ choice: LibraryViewChoice, for userId: LowercaseUUID) {
        defaults.set(choice.rawValue, forKey: Self.libraryViewKey(for: userId))
        libraryViewRevision += 1
    }

    /// Whether this account said "Not now" to the recovery-key reminder on this device.
    public func isRecoveryReminderDismissed(for userId: LowercaseUUID) -> Bool {
        _ = recoveryReminderRevision
        return defaults.object(forKey: Self.recoveryReminderKey(for: userId)) != nil
    }

    /// Kept after sign-out. It holds no secret.
    public func dismissRecoveryReminder(for userId: LowercaseUUID) {
        defaults.set("dismissed", forKey: Self.recoveryReminderKey(for: userId))
        recoveryReminderRevision += 1
    }
}
