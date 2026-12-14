import Foundation

/// The sign-in providers the app offers besides email, in the web's order
/// (`src/components/Auth.tsx`): Google, then GitHub. Nothing else can be asked for: a
/// name that is not one of these does not make a provider.
public enum OAuthProvider: String, CaseIterable, Sendable {
    case google
    case github

    /// The button's label, as on the web.
    public var label: String {
        switch self {
        case .google: "Google"
        case .github: "GitHub"
        }
    }
}

/// The URL the auth server sends the browser sheet back to after the provider:
/// `com.yidhan.app://auth-callback`. The owner adds it to Supabase's Redirect URLs by hand
/// (`docs/setup/github-oauth-setup.md`), and `ios/Info.plist` registers the scheme.
public enum OAuthCallback {
    public static let scheme = "com.yidhan.app"
    public static let host = "auth-callback"
    public static let url = URL(string: "\(scheme)://\(host)")!

    /// What a URL is, as an auth callback.
    public enum Parsed: Equatable, Sendable {
        /// The callback, with one authorization code.
        case code(String)
        /// The callback, carrying an error from the provider or the auth server.
        case providerError
        /// The callback, with no usable code.
        case noCode
        /// Not the callback: another scheme, another host, a path, a port or a user.
        case notTheCallback
    }

    /// The parameter names the auth server uses for an error. Any of them, in the query
    /// or the fragment, makes the callback an error, even next to a code.
    static let errorNames: Set<String> = ["error", "error_code", "error_description"]

    /// Reads a URL as an auth callback. Exact match only: scheme `com.yidhan.app`, host
    /// `auth-callback`, no path beyond `/`, no port, no user. The code comes from the
    /// query, once, and must look like a code.
    public static func parse(_ url: URL) -> Parsed {
        guard
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == scheme,
            components.host?.lowercased() == host,
            components.port == nil,
            components.user == nil,
            components.password == nil,
            components.path.isEmpty || components.path == "/"
        else {
            return .notTheCallback
        }

        let query = components.queryItems ?? []
        let fragment = fragmentItems(components.percentEncodedFragment)
        if (query + fragment).contains(where: { errorNames.contains($0.name) }) {
            return .providerError
        }
        let codes = query.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, isPlausibleCode(code) else {
            return .noCode
        }
        return .code(code)
    }

    /// Supabase's codes are UUIDs. Allow the URL-safe characters, and a sane length, so
    /// nothing odd is ever sent to the token endpoint.
    static func isPlausibleCode(_ code: String) -> Bool {
        guard (8...512).contains(code.utf8.count) else { return false }
        return code.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", "-", ".", "_", "~": true
            default: false
            }
        }
    }

    private static func fragmentItems(_ fragment: String?) -> [URLQueryItem] {
        guard let fragment, !fragment.isEmpty else { return [] }
        var components = URLComponents()
        components.percentEncodedQuery = fragment
        return components.queryItems ?? []
    }
}

/// The browser sheet an OAuth sign-in runs in, and the window it is shown over. The app
/// uses `ASWebAuthenticationSession` (`SystemWebAuthenticationSession`); tests use a fake
/// that returns a callback URL, an error or a cancel.
public protocol WebAuthenticationSession: Sendable {
    /// Opens `url` in the sheet. Returns the URL the flow ended on, whose scheme is
    /// `callbackScheme`. Throws `WebAuthenticationError.cancelled` when the reader closed
    /// the sheet or `cancel()` closed it.
    @MainActor func authenticate(url: URL, callbackScheme: String) async throws -> URL

    /// Closes the sheet, if one is showing.
    @MainActor func cancel()
}

public enum WebAuthenticationError: Error, Equatable, Sendable {
    /// The reader closed the sheet, or the app did.
    case cancelled
    /// The sheet could not open, or ended some other way.
    case failed
}

/// Why an OAuth sign-in did not sign anyone in. No case carries the callback URL, the
/// code, a token or the server's text.
public enum OAuthSignInError: Error, Equatable, Sendable {
    /// The reader closed the sheet. Nothing is said.
    case cancelled
    /// A flow is already running. No second sheet opens.
    case alreadyRunning
    /// This backend has no OAuth sign-in.
    case notOffered
    /// The sheet could not open or failed.
    case webSessionFailed
    /// The callback carried an error from the provider or the auth server.
    case providerError
    /// The callback carried no usable code.
    case noCode
    /// The sheet ended on a URL that is not the auth callback.
    case notTheCallback
    /// This code was already exchanged once. Nothing is sent.
    case codeAlreadyUsed
    /// The flow was ended (a sign-out) before its result arrived. Any session it made
    /// has been removed.
    case interrupted
}
