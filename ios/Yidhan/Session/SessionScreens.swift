import SwiftUI
import YidhanCore

// The screens of milestone 166-1. Each takes plain values and closures, so the debug
// gallery can show any state without a server. `SessionRootView` binds them to
// `AppSession`.

/// No project host or key in this build. Only the owner or a developer sees this.
struct NotConfiguredScreen: View {
    var body: some View {
        SessionSheet {
            SessionTitle(text: "Not configured")
            SessionBody(text: "This build has no Supabase project, so it cannot sign in. Set YIDHAN_SUPABASE_HOST and YIDHAN_SUPABASE_ANON_KEY in ios/Config/Local.xcconfig and build again. The steps are in docs/setup/ios-build.md.")
                .padding(.top, 8)
        }
    }
}

/// Email and password, as on the web's sign-in panel. Sign-up, password reset and
/// Google, GitHub and Apple sign-in come later (169).
struct SignInScreen: View {
    let error: String?
    let isWorking: Bool
    let onSignIn: (_ email: String, _ password: String) -> Void
    var initialEmail = ""
    /// The provider whose sheet is running: its button reads "Redirecting...".
    var oauthProvider: OAuthProvider? = nil
    var onOAuth: (OAuthProvider) -> Void = { _ in }

    @State private var email = ""
    @State private var password = ""
    @FocusState private var focus: Field?

    private enum Field { case email, password }

    var body: some View {
        SessionSheet {
            LogoMark()
                .frame(width: 44, height: 44)
                .padding(.bottom, 16)
            SessionTitle(text: "Welcome back")
                .padding(.bottom, 24)

            // As on the web: Google and GitHub first, then email.
            OAuthButtonRow(working: oauthProvider, isEnabled: !isWorking) { provider in
                focus = nil
                onOAuth(provider)
            }
            .padding(.bottom, 20)
            OrContinueWithEmail()
                .padding(.bottom, 20)

            SessionField(label: "Email") {
                TextField("", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .email)
                    .onSubmit { focus = .password }
            }
            .padding(.bottom, 16)

            SessionField(label: "Password") {
                SecureField("", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focus, equals: .password)
                    .onSubmit(submit)
            }
            .padding(.bottom, 20)

            if let error {
                SessionNotice(text: error)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 16)
            }

            SessionPrimaryButton(title: "Sign in", isBusy: isWorking && oauthProvider == nil, isEnabled: canSubmit && !isWorking, action: submit)
        }
        .onAppear { if email.isEmpty { email = initialEmail } }
    }

    private var canSubmit: Bool {
        !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private func submit() {
        guard canSubmit, !isWorking else { return }
        focus = nil
        onSignIn(email, password)
    }
}

/// "Unlock your notes", after the web's unlock panel. "Use your recovery key" swaps the
/// passphrase form for `RecoveryKeyForm`, as on the web. When Face ID unlock is on and a
/// key is stored, a "Unlock with Face ID" button sits above the passphrase form, which
/// stays. The prompt never opens on its own: the reader taps the button.
struct UnlockScreen: View {
    let notice: String?
    let lockoutSeconds: Int?
    let isWorking: Bool
    var usesRecoveryKey = false
    var hasRecoveryKey = false
    let onUnlock: (_ passphrase: String) -> Void
    var onUseRecoveryKey: () -> Void = {}
    var onUsePassphrase: () -> Void = {}
    var onRecoveryKey: (_ recoveryKey: String) -> Void = { _ in }
    /// Face ID or Touch ID, when offered.
    var biometricOffer: BiometricKind? = nil
    var onBiometric: () -> Void = {}
    /// Face ID is starting by itself: the form waits, so it does not flash up first.
    var biometricStarting = false
    var onShowPassphrase: () -> Void = {}
    let onSignOut: () -> Void

    @State private var passphrase = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        SessionSheet {
            SessionTitle(text: UnlockCopy.title)
                .padding(.bottom, biometricWait == nil ? 8 : 24)
            if let biometricWait {
                BiometricUnlockButton(kind: biometricWait, isWorking: isWorking, action: onBiometric)
                    .padding(.bottom, 8)
                SessionQuietButton(title: UnlockCopy.usePassphrase, action: onShowPassphrase)
                    .accessibilityIdentifier("unlock-use-passphrase")
            } else {
                SessionBody(text: bodyText)
                    .padding(.bottom, 24)
            }

            if biometricWait != nil {
                EmptyView()
            } else if usesRecoveryKey {
                RecoveryKeyForm(notice: notice, isWorking: isWorking, onSubmit: onRecoveryKey, onUsePassphrase: onUsePassphrase)
            } else {
                passphraseForm
            }
        }
        // With Face ID offered, the keyboard does not open over its button.
        .onAppear { if !usesRecoveryKey, biometricOffer == nil { fieldFocused = true } }
    }

    /// The kind to wait for, while Face ID starts by itself.
    private var biometricWait: BiometricKind? {
        guard biometricStarting, !usesRecoveryKey else { return nil }
        return biometricOffer
    }

    private var bodyText: String {
        if usesRecoveryKey { return UnlockCopy.bodyForRecoveryKey }
        return hasRecoveryKey ? UnlockCopy.bodyWithRecoveryKey : UnlockCopy.bodyWithoutRecoveryKey
    }

    @ViewBuilder private var passphraseForm: some View {
            if let biometricOffer {
                BiometricUnlockButton(kind: biometricOffer, isWorking: isWorking, action: onBiometric)
                    .padding(.bottom, 20)
            }
            SessionField(label: UnlockCopy.fieldLabel) {
                SecureField(UnlockCopy.placeholder, text: $passphrase, prompt: Text(UnlockCopy.placeholder).foregroundStyle(Theme.textPlaceholder))
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($fieldFocused)
                    .onSubmit(submit)
            }
            .padding(.bottom, 16)

            if let notice {
                SessionNotice(text: notice)
                    .padding(.bottom, 16)
            }

            SessionPrimaryButton(title: buttonTitle, isBusy: isWorking, isEnabled: canSubmit, action: submit)
                .padding(.bottom, 8)
            SessionQuietButton(title: UnlockCopy.useRecoveryKey) {
                guard !isWorking else { return }
                passphrase = ""
                onUseRecoveryKey()
            }
            SessionQuietButton(title: "Sign out", action: onSignOut)
    }

    private var buttonTitle: String {
        if isWorking { return UnlockCopy.buttonBusy }
        if let lockoutSeconds { return UnlockCopy.lockedButton(seconds: lockoutSeconds) }
        return UnlockCopy.button
    }

    private var canSubmit: Bool {
        !passphrase.isEmpty && lockoutSeconds == nil
    }

    /// Takes the passphrase out of the field once and clears the field before the unlock
    /// starts, so the text does not sit in view state while Argon2id runs.
    private func submit() {
        guard canSubmit, !isWorking else { return }
        let typed = passphrase
        passphrase = ""
        onUnlock(typed)
    }
}

/// The account has never set a passphrase. Setup is on the web.
struct NeedsWebSetupScreen: View {
    let onSignOut: () -> Void

    var body: some View {
        SessionSheet {
            SessionTitle(text: UnlockCopy.notSetUpTitle)
                .padding(.bottom, 8)
            SessionBody(text: UnlockCopy.notSetUpBody)
                .padding(.bottom, 24)
            SessionQuietButton(title: "Sign out", action: onSignOut)
        }
    }
}

#Preview("Sign in, light") {
    SignInScreen(error: SignInErrorText.invalidCredentials, isWorking: false, onSignIn: { _, _ in })
        .preferredColorScheme(.light)
}

#Preview("Unlock with Face ID, light") {
    UnlockScreen(notice: nil, lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, biometricOffer: .faceID, onSignOut: {})
        .preferredColorScheme(.light)
}

#Preview("Unlock, dark") {
    UnlockScreen(notice: UnlockCopy.wrongPassphrase(attemptsRemaining: 4), lockoutSeconds: nil, isWorking: false, onUnlock: { _ in }, onSignOut: {})
        .preferredColorScheme(.dark)
}
