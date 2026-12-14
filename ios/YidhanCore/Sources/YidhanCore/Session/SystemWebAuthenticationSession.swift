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
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme, completionHandler: Self.completionHandler(for: id, owner: self))
            session.prefersEphemeralWebBrowserSession = true
            session.presentationContextProvider = anchor
            self.continuation = continuation
            running = session
            runningID = id
            if !session.start() {
                finish(id, .failed)
            }
        }
    }

    public func cancel() {
        guard let session = running, let id = runningID else { return }
        // The sheet's own handler may not run after a cancel from code, so answer now.
        finish(id, .cancelled)
        session.cancel()
    }

    /// How a sheet ended, reduced to what crosses to the main actor. The system's error
    /// is never passed on: it can name the URL.
    enum Outcome: Sendable {
        case callback(URL)
        case cancelled
        case failed
    }

    /// The sheet's completion handler. Apple does not say which thread it runs on, so it
    /// reduces the result to an `Outcome` where it is called, then hops to the main actor.
    /// It never assumes it is already there.
    nonisolated static func completionHandler(for id: UUID, owner: SystemWebAuthenticationSession) -> @Sendable (URL?, (any Error)?) -> Void {
        { [weak owner] callbackURL, error in
            let outcome: Outcome
            if let callbackURL, error == nil {
                outcome = .callback(callbackURL)
            } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                outcome = .cancelled
            } else {
                outcome = .failed
            }
            Task { @MainActor in owner?.finish(id, outcome) }
        }
    }

    /// Resumes the waiting call once, whatever ends its sheet first. A handler for a sheet
    /// that is no longer the running one changes nothing.
    private func finish(_ id: UUID, _ outcome: Outcome) {
        guard id == runningID, let continuation else { return }
        self.continuation = nil
        running = nil
        runningID = nil
        switch outcome {
        case .callback(let url): continuation.resume(returning: url)
        case .cancelled: continuation.resume(throwing: WebAuthenticationError.cancelled)
        case .failed: continuation.resume(throwing: WebAuthenticationError.failed)
        }
    }

    #if DEBUG
    /// Debug self-check: drives the real completion handler from background threads with
    /// no sheet, as the system might. Returns one line per check, "ok" or "FAIL".
    public func selfCheckCompletionOffTheMainThread() async -> [String] {
        var lines: [String] = []
        let url = URL(string: "com.yidhan.app://auth-callback?code=self-check-not-a-code")!

        // 1. A callback from a background thread reaches the waiting call, once.
        let id = UUID()
        let handler = Self.completionHandler(for: id, owner: self)
        let result: Result<URL, any Error> = await withCheckedContinuation { outer in
            Task { @MainActor in
                do {
                    let returned = try await withCheckedThrowingContinuation { (inner: CheckedContinuation<URL, any Error>) in
                        self.continuation = inner
                        self.runningID = id
                        DispatchQueue.global(qos: .userInitiated).async {
                            handler(url, nil)
                            // A second answer for the same sheet must change nothing.
                            handler(nil, ASWebAuthenticationSessionError(.canceledLogin))
                        }
                    }
                    outer.resume(returning: .success(returned))
                } catch {
                    outer.resume(returning: .failure(error))
                }
            }
        }
        lines.append((try? result.get()) == url ? "ok: background callback resumed once with the URL" : "FAIL: background callback")

        // 2. A late handler for an older sheet does not answer the next sheet.
        let oldHandler = Self.completionHandler(for: UUID(), owner: self)
        let nextID = UUID()
        let nextHandler = Self.completionHandler(for: nextID, owner: self)
        let next: Result<URL, any Error> = await withCheckedContinuation { outer in
            Task { @MainActor in
                do {
                    let returned = try await withCheckedThrowingContinuation { (inner: CheckedContinuation<URL, any Error>) in
                        self.continuation = inner
                        self.runningID = nextID
                        DispatchQueue.global().async {
                            oldHandler(nil, ASWebAuthenticationSessionError(.canceledLogin))
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { nextHandler(url, nil) }
                        }
                    }
                    outer.resume(returning: .success(returned))
                } catch {
                    outer.resume(returning: .failure(error))
                }
            }
        }
        lines.append((try? next.get()) == url ? "ok: an older sheet's handler did not answer the next one" : "FAIL: older handler answered")

        // 3. A cancel from the system, off the main thread, reads as cancelled.
        let cancelID = UUID()
        let cancelHandler = Self.completionHandler(for: cancelID, owner: self)
        let cancelled: Result<URL, any Error> = await withCheckedContinuation { outer in
            Task { @MainActor in
                do {
                    let returned = try await withCheckedThrowingContinuation { (inner: CheckedContinuation<URL, any Error>) in
                        self.continuation = inner
                        self.runningID = cancelID
                        DispatchQueue.global().async { cancelHandler(nil, ASWebAuthenticationSessionError(.canceledLogin)) }
                    }
                    outer.resume(returning: .success(returned))
                } catch {
                    outer.resume(returning: .failure(error))
                }
            }
        }
        if case .failure(WebAuthenticationError.cancelled) = cancelled {
            lines.append("ok: a background cancel reads as cancelled")
        } else {
            lines.append("FAIL: background cancel")
        }
        return lines
    }
    #endif
}

/// The window the sheet is shown over: the key window of the foreground scene. The SDK
/// marks `ASWebAuthenticationPresentationContextProviding` `NS_SWIFT_UI_ACTOR`, so the
/// system calls this on the main actor and the compiler knows it: no assumption needed.
@MainActor
private final class KeyWindowAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        do {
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
