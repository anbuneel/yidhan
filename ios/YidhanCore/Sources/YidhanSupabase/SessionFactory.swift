import Foundation
import Supabase
import YidhanCore

/// Builds the app's session from its Info.plist. With no configuration the session has no
/// gateway: no Supabase client and no URL session are created, so nothing can reach the
/// network.
public enum SessionFactory {
    @MainActor
    public static func makeSession(
        infoDictionary: [String: Any]?,
        urlSession: @autoclosure () -> URLSession = URLSession(configuration: .ephemeral),
        storage: @autoclosure () -> any AuthLocalStorage = KeychainLocalStorage(service: "com.yidhan.app.auth")
    ) -> AppSession {
        guard let configuration = SupabaseConfiguration(infoDictionary: infoDictionary) else {
            return AppSession(gateway: nil)
        }
        #if os(iOS)
        let webSession: (any WebAuthenticationSession)? = SystemWebAuthenticationSession()
        #else
        let webSession: (any WebAuthenticationSession)? = nil
        #endif
        return AppSession(gateway: SupabaseAuthGateway(configuration: configuration, urlSession: urlSession(), storage: storage(), webSession: webSession))
    }
}
