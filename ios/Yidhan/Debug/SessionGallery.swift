#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only way to open one sign-in or vault screen in a given state, for screenshots
/// without a server. Compiled out of release builds.
///
///     xcrun simctl launch booted com.yidhan.app -SessionGallery wrong-passphrase
///
/// States: not-configured, sign-in, sign-in-error, unlock, wrong-passphrase, lockout,
/// needs-web-setup, unlocked.
struct SessionGallery: View {
    let state: String

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SessionGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    var body: some View {
        switch state {
        case "not-configured":
            NotConfiguredScreen()
        case "sign-in":
            SignInScreen(error: nil, isWorking: false, onSignIn: { _, _ in })
        case "sign-in-error":
            SignInScreen(error: SignInErrorText.invalidCredentials, isWorking: false, onSignIn: { _, _ in }, initialEmail: "reader@example.com")
        case "unlock":
            UnlockScreen(notice: nil, lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "wrong-passphrase":
            UnlockScreen(notice: UnlockCopy.wrongPassphrase(attemptsRemaining: 4), lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "lockout":
            UnlockScreen(notice: UnlockCopy.lockedOut(seconds: 60), lockoutSeconds: 60, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "needs-web-setup":
            NeedsWebSetupScreen(onSignOut: {})
        case "unlocked":
            UnlockedPlaceholderScreen(onLock: {}, onSignOut: {})
        default:
            Text("Unknown gallery state: \(state)")
        }
    }
}
#endif
