import Foundation

/// Which stored link targets the reader may open.
///
/// A note's `href` is untrusted input. Only `http`, `https`, `mailto` and `tel` open;
/// anything else renders as plain text and opens nothing. `tel` joined in 171-2, since
/// the web's link popover writes phone links and its reader keeps them; the system
/// asks before it calls. The rule is strict on purpose, so a
/// target that a browser would quietly repair is refused rather than guessed at:
///
/// - The scheme must be written exactly `http:`, `https:`, `mailto:` or `tel:`, in lower
///   case.
///   `HTTPS:` and ` https:` are refused, which also refuses ` JavaScript:`.
/// - The whole target must be free of ASCII whitespace and control characters, so
///   `java\tscript:` and a target padded with spaces or a newline are refused.
/// - `http` and `https` need a host. `mailto` and `tel` need something after the colon.
///   A phone number written with spaces (`tel:+1 555 1234`, which the web stores) is
///   refused with every other target that holds whitespace.
/// - Foundation must parse the target to a URL with the same scheme.
///
/// Relative targets, empty targets and every other scheme give nil.
public enum LinkPolicy {
    /// The schemes that open.
    public static let allowedSchemes: [String] = ["http", "https", "mailto", "tel"]

    /// The URL to open for a stored `href`, or nil when it must not open.
    public static func openableURL(for href: String?) -> URL? {
        guard let href, !href.isEmpty else { return nil }
        guard !href.unicodeScalars.contains(where: isRefusedScalar) else { return nil }
        guard let scheme = allowedSchemes.first(where: { href.hasPrefix($0 + ":") }) else { return nil }
        guard let url = URL(string: href), url.scheme == scheme else { return nil }
        switch scheme {
        case "mailto", "tel":
            guard href.count > scheme.count + 1 else { return nil }
        default:
            guard let host = url.host(), !host.isEmpty else { return nil }
        }
        return url
    }

    /// True when a URL handed back by the system is one the policy would open. The view
    /// checks this again before opening, so a link can never open through some other path.
    public static func isOpenable(_ url: URL) -> Bool {
        openableURL(for: url.absoluteString) != nil
    }

    /// ASCII whitespace and control characters (C0, DEL, C1), plus Unicode line and
    /// paragraph separators and the byte-order mark. None belongs in a link target.
    private static func isRefusedScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x20, 0x7F...0x9F, 0x2028, 0x2029, 0xFEFF: true
        default: false
        }
    }
}
