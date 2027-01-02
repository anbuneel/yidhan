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
/// wrong-passphrase, lockout, unlock-sign-out-unknown (the sign-out confirmation with
/// no count), key-not-in-table, recovery-key, recovery-key-invalid,
/// recovery-key-wrong, recovery-key-none, recovery-key-failed, new-passphrase,
/// new-passphrase-too-short, new-passphrase-few-classes, new-passphrase-mismatch,
/// new-passphrase-offline, new-passphrase-changed, new-passphrase-not-saved,
/// new-passphrase-saving. Setup on the phone (169-5): setup-passphrase (with a random
/// suggested passphrase), setup-own (the suggestion hidden, own fields),
/// setup-passphrase-typed (the strength meter and the mismatch line, no real text),
/// setup-too-short, setup-mismatch, setup-preparing, setup-key, setup-confirm,
/// setup-confirm-not-saved, setup-confirm-offline, setup-confirm-failed, setup-saving,
/// setup-words (two of the suggested words), setup-words-wrong, setup-words-not-saved,
/// setup-words-saving, setup-elsewhere (the unlock screen after another device finished first).
/// Deletion (169-5): welcome-back, welcome-back-error, welcome-back-staying, farewell
/// (the sign-in screen with the line after a request). Settings has the rest
/// (`SettingsGallery`). The library has its own gallery (`LibraryGallery`).
struct SessionGallery: View {
    let state: String

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-SessionGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    var body: some View {
        screen
            // `-GalleryScroll center|bottom`: opens a long screen scrolled, for
            // screenshots at the largest text sizes.
            .defaultScrollAnchor(Self.scrollAnchor)
    }

    private static var scrollAnchor: UnitPoint? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-GalleryScroll"), index + 1 < arguments.count else { return nil }
        switch arguments[index + 1] {
        case "center": return .center
        case "bottom": return .bottom
        default: return nil
        }
    }

    @ViewBuilder private var screen: some View {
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
        case "unlock-sign-out-unknown":
            // The sign-out confirmation over the unlock screen, when the count cannot be read.
            UnlockScreen(notice: nil, lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
                .signOutConfirmation(.unknown, onConfirm: {}, onCancel: {})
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
        case "key-not-in-table":
            UnlockScreen(notice: UnlockCopy.keyNotInTable, lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "setup-passphrase":
            setup(.passphrase)
        case "setup-own":
            // "Type my own instead": the suggestion hidden.
            ownStep(error: nil)
        case "setup-passphrase-typed":
            SessionSheet {
                SetupPassphraseStep(error: nil, isWorking: false, typesOwn: .constant(true), onContinue: { _, _ in }, onSignOut: {}, initialPassphrase: "gallery-text-1", initialConfirmation: "gallery-text")
            }
        case "setup-too-short":
            ownStep(error: PassphrasePolicy.Violation.tooShort.message)
        case "setup-mismatch":
            ownStep(error: SetupCopy.mismatch)
        case "setup-preparing":
            setup(.passphrase, isWorking: true)
        case "setup-key":
            setup(.recoveryKey)
        case "setup-confirm":
            setup(.confirmRecoveryKey)
        case "setup-confirm-not-saved":
            setup(.confirmRecoveryKey, error: SetupCopy.notSavedYet, writeSent: true)
        case "setup-confirm-offline":
            setup(.confirmRecoveryKey, error: SetupCopy.offline)
        case "setup-confirm-failed":
            setup(.confirmRecoveryKey, error: SetupCopy.failed)
        case "setup-saving":
            setup(.confirmRecoveryKey, isWorking: true)
        case "setup-words":
            setup(.checkWords)
        case "setup-words-wrong":
            setup(.checkWords, error: SetupCopy.wrongWords)
        case "setup-words-not-saved":
            setup(.checkWords, error: SetupCopy.notSavedYet, writeSent: true)
        case "setup-words-saving":
            setup(.checkWords, isWorking: true)
        case "setup-elsewhere":
            UnlockScreen(notice: SetupCopy.setUpElsewhere, lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        case "welcome-back":
            welcomeBack(error: nil, isWorking: false)
        case "welcome-back-error":
            welcomeBack(error: DeletionCopy.generic, isWorking: false)
        case "welcome-back-staying":
            welcomeBack(error: nil, isWorking: true)
        case "farewell":
            SignInScreen(error: nil, isWorking: false, onSignIn: { _, _ in })
                .overlay(alignment: .top) {
                    DeletionBanner(text: DeletionCopy.farewell(date: DeletionCopy.date(Self.galleryRelease)), onDismiss: {})
                }
        default:
            Text("Unknown gallery state: \(state)")
        }
    }

    /// The recovery-key form with an empty field. No key text is ever put in it here.
    private func recoveryKey(notice: String?) -> some View {
        UnlockScreen(notice: notice, lockoutSeconds: nil, isWorking: false, usesRecoveryKey: true, hasRecoveryKey: true, onUnlock: { _ in }, onSignOut: {})
    }

    /// A made-up recovery key: 52 characters of the base32 alphabet, never a real one.
    static let galleryKey = "GALL-ERYK-EYAB-CDEF-GHIJ-KLMN-OPQR-STUV-WXYZ-2345-6723-4567-ABCD"
    private static let galleryRelease = Date(timeIntervalSince1970: 1_798_452_000)

    /// A fresh random suggestion each launch, never a fixed one: no passphrase in the
    /// repository looks like one to use.
    private static let gallerySuggestion = PassphraseSuggestion.make()

    private func setup(_ step: AppSession.SetupStep, error: String? = nil, isWorking: Bool = false, writeSent: Bool = false) -> some View {
        SetupScreen(
            step: step, recoveryKey: Self.galleryKey, wordPositions: [1, 4], error: error, isWorking: isWorking, writeSent: writeSent,
            suggestion: SetupSuggestion(text: Self.gallerySuggestion),
            onContinue: { _, _ in }, onSaved: {}, onBack: {}, onShowAgain: {}, onSave: { _ in }, onCheckWords: { _ in }, onSignOut: {}
        )
    }

    private func ownStep(error: String?) -> some View {
        SessionSheet {
            SetupPassphraseStep(error: error, isWorking: false, suggestion: SetupSuggestion(text: Self.gallerySuggestion), typesOwn: .constant(true), onContinue: { _, _ in }, onSignOut: {})
        }
    }

    private func welcomeBack(error: String?, isWorking: Bool) -> some View {
        WelcomeBackScreen(
            request: AccountDeletionStatus(state: .pending, releaseAt: Date().addingTimeInterval(9 * 86_400 - 60), cancelledAt: nil),
            now: Date(), error: error, isWorking: isWorking, onStay: {}, onContinue: {}
        )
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
