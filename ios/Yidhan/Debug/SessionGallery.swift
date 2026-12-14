#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only way to open one sign-in or vault screen in a given state, for screenshots
/// without a server. Compiled out of release builds.
///
///     xcrun simctl launch booted com.yidhan.app -SessionGallery wrong-passphrase
///
/// States: not-configured, sign-in, sign-in-error, sign-in-oauth-working,
/// sign-in-oauth-error, check-web-session (the sheet's completion handler driven from
/// background threads, no sheet; writes `Documents/web-session-self-check.txt`), unlock, unlock-with-recovery-key,
/// wrong-passphrase, lockout, needs-web-setup, recovery-key, recovery-key-invalid,
/// recovery-key-wrong, recovery-key-none, recovery-key-failed, new-passphrase,
/// new-passphrase-too-short, new-passphrase-few-classes, new-passphrase-mismatch,
/// new-passphrase-offline, new-passphrase-changed, new-passphrase-not-saved,
/// new-passphrase-saving. The library has its own gallery (`LibraryGallery`).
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
        case "sign-in-oauth-working":
            // The Google sheet is up: its button reads "Redirecting...", the rest wait.
            SignInScreen(error: nil, isWorking: true, onSignIn: { _, _ in }, oauthProvider: .google)
        case "check-web-session":
            WebSessionSelfCheckView()
        case "sign-in-oauth-error":
            // A GitHub sign-in that came back with an error from the provider.
            SignInScreen(error: SignInErrorText.generic, isWorking: false, onSignIn: { _, _ in })
        case "unlock":
            UnlockScreen(notice: nil, lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "unlock-with-recovery-key":
            UnlockScreen(notice: nil, lockoutSeconds: nil, isWorking: false, hasRecoveryKey: true, onUnlock: { _ in }, onSignOut: {})
        case "recovery-key":
            recoveryKey(notice: nil)
        case "recovery-key-invalid":
            recoveryKey(notice: RecoveryCopy.invalidKey)
        case "recovery-key-wrong":
            recoveryKey(notice: RecoveryCopy.wrongKey)
        case "recovery-key-none":
            recoveryKey(notice: RecoveryCopy.noRecoveryKey)
        case "recovery-key-failed":
            recoveryKey(notice: RecoveryCopy.unlockFailed)
        case "new-passphrase":
            newPassphrase(error: nil)
        case "new-passphrase-too-short":
            newPassphrase(error: PassphrasePolicy.Violation.tooShort.message)
        case "new-passphrase-few-classes":
            newPassphrase(error: PassphrasePolicy.Violation.tooFewCharacterClasses.message)
        case "new-passphrase-mismatch":
            newPassphrase(error: RecoveryCopy.mismatch)
        case "new-passphrase-offline":
            newPassphrase(error: RecoveryCopy.offline)
        case "new-passphrase-changed":
            newPassphrase(error: RecoveryCopy.changedElsewhere)
        case "new-passphrase-not-saved":
            newPassphrase(error: RecoveryCopy.mayNotHaveSaved)
        case "new-passphrase-saving":
            NewPassphraseScreen(error: nil, isWorking: true, onSave: { _, _ in }, onCancel: {})
        case "wrong-passphrase":
            UnlockScreen(notice: UnlockCopy.wrongPassphrase(attemptsRemaining: 4), lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "lockout":
            UnlockScreen(notice: UnlockCopy.lockedOut(seconds: 60), lockoutSeconds: 60, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "needs-web-setup":
            NeedsWebSetupScreen(onSignOut: {})
        default:
            Text("Unknown gallery state: \(state)")
        }
    }

    /// The recovery-key form with an empty field. No key text is ever put in it here.
    private func recoveryKey(notice: String?) -> some View {
        UnlockScreen(notice: notice, lockoutSeconds: nil, isWorking: false, usesRecoveryKey: true, hasRecoveryKey: true, onUnlock: { _ in }, onSignOut: {})
    }

    private func newPassphrase(error: String?) -> some View {
        NewPassphraseScreen(error: error, isWorking: false, onSave: { _, _ in }, onCancel: {})
    }
}
#endif

#if DEBUG
/// Runs `SystemWebAuthenticationSession.selfCheckCompletionOffTheMainThread()` and shows
/// and saves the lines. No sheet opens and nothing reaches the network.
struct WebSessionSelfCheckView: View {
    @State private var lines: [String] = ["running"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(lines, id: \.self) { Text($0).font(.footnote.monospaced()) }
        }
        .padding()
        .task {
            let result = await SystemWebAuthenticationSession().selfCheckCompletionOffTheMainThread()
            lines = result
            let file = URL.documentsDirectory.appending(path: "web-session-self-check.txt")
            try? result.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        }
    }
}
#endif
