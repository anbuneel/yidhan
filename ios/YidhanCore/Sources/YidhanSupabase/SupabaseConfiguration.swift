import Foundation

/// The Supabase project the app talks to, read from the app's Info.plist.
///
/// The values come from build settings: `YIDHAN_SUPABASE_HOST` and
/// `YIDHAN_SUPABASE_ANON_KEY`, empty in `ios/Config/Yidhan.xcconfig` and set in the
/// gitignored `ios/Config/Local.xcconfig`. The host is a bare host name, such as
/// `abcd.supabase.co`, because `//` starts a comment in an xcconfig file.
///
/// With either value empty there is no configuration, the app shows "not configured",
/// and no network call is made.
public struct SupabaseConfiguration: Sendable, Equatable {
    public static let hostKey = "YidhanSupabaseHost"
    public static let anonKeyKey = "YidhanSupabaseAnonKey"

    public let url: URL
    public let anonKey: String

    /// Nil when either value is missing or empty, or the host is not a bare host name.
    public init?(host: String?, anonKey: String?) {
        let host = (host ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let anonKey = (anonKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !anonKey.isEmpty else { return nil }
        // A build setting that was never substituted reads as "$(NAME)"; the example
        // file's placeholders start with YOUR_.
        guard !host.contains("$("), !anonKey.contains("$("), !host.contains("YOUR_"), !anonKey.contains("YOUR_") else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard host.unicodeScalars.allSatisfy(allowed.contains), host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        guard let url = components.url, url.host() != nil else { return nil }
        self.url = url
        self.anonKey = anonKey
    }

    /// Reads the two Info.plist values.
    public init?(infoDictionary: [String: Any]?) {
        self.init(
            host: infoDictionary?[Self.hostKey] as? String,
            anonKey: infoDictionary?[Self.anonKeyKey] as? String
        )
    }
}
