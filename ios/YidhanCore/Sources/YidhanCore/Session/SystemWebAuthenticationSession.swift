// The real browser sheet, for the app only. It is compiled for iOS, never for the Mac
// that runs `swift test`, so no test can open a browser or reach a provider's page.
#if os(iOS)
import AuthenticationServices
import UIKit

/// `ASWebAuthenticationSession`, shown over the app's key window.
///
/// The sheet is **ephemeral** (`prefersEphemeralWebBrowserSession`): it shares no cookies
/// with Safari and keeps none after it closes. So after a sign-out, the next Google or
/// GitHub sign-in asks which account to use again, instead of signing the last person
/// straight back in from a cookie, and nothing of one person's provider session is left
/// for the next person on the device. iOS also skips its "wants to use … to sign in"
/// alert for an ephemeral sheet. The cost: the reader types their provider sign-in each
/// time (a password manager can fill it).
@MainActor
public final class SystemWebAuthenticationSession: NSObject, WebAuthenticationSession {
    private var running: ASWebAuthenticationSession?
    /// Which sheet `continuation` belongs to, so a closed sheet's late handler cannot
    /// answer the next sheet's call.
    private var runningID: UUID?
    private var continuation: CheckedContinuation<URL, any Error>?
    private let anchor = KeyWindowAnchor()

    public override init() {
        super.init()
    }

    public func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        // One sheet at a time. The gateway already allows one flow only.
        guard running == nil else { throw WebAuthenticationError.failed }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                MainActor.assumeIsolated {
                    self?.finish(id, callbackURL: callbackURL, error: error)
                }
            }
            session.prefersEphemeralWebBrowserSession = true
            session.presentationContextProvider = anchor
            self.continuation = continuation
            running = session
            runningID = id
            if !session.start() {
                finish(id, callbackURL: nil, error: WebAuthenticationError.failed)
            }
        }
    }

    public func cancel() {
        guard let session = running, let id = runningID else { return }
        // The sheet's own handler may not run after a cancel from code, so answer now.
        finish(id, callbackURL: nil, error: WebAuthenticationError.cancelled)
        session.cancel()
    }

    /// Resumes the waiting call once, whatever ends its sheet first.
    private func finish(_ id: UUID, callbackURL: URL?, error: (any Error)?) {
        guard id == runningID, let continuation else { return }
        self.continuation = nil
        running = nil
        runningID = nil
        if let callbackURL, error == nil {
            continuation.resume(returning: callbackURL)
        } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
            continuation.resume(throwing: WebAuthenticationError.cancelled)
        } else if let error = error as? WebAuthenticationError {
            continuation.resume(throwing: error)
        } else {
            // Never pass the system's error on: it can name the URL.
            continuation.resume(throwing: WebAuthenticationError.failed)
        }
    }
}

/// The window the sheet is shown over: the key window of the foreground scene.
private final class KeyWindowAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let foreground = scenes.filter { $0.activationState == .foregroundActive }
            for scene in foreground + scenes {
                if let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first {
                    return window
                }
            }
            // No window at all: the app is not on screen, so the sheet has nowhere to go.
            if let scene = scenes.first { return ASPresentationAnchor(windowScene: scene) }
            return ASPresentationAnchor()
        }
    }
}
#endif
