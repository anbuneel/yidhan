import SwiftUI
import UIKit
import UniformTypeIdentifiers
import YidhanCore

// New account setup on the phone (169-5), after the web's `PassphraseSetup.tsx` and
// `RecoveryKeyKit.tsx`: a passphrase, the recovery key shown once and typed back, then
// "Your notes are ready".
//
// The passphrase and the typed key live only in each view's @State, are taken out once
// on submit and cleared at that moment. The recovery key on screen comes from
// `AppSession.setupRecoveryKey`, which is cleared once the write is confirmed. Nothing
// here logs or stores either. Copy puts the key on this device's pasteboard only, for
// two minutes; Share hands the kit text to the share sheet, where the reader picks a
// password manager, Notes, Files or a printer.

/// The setup screen for the step the session is on.
struct SetupScreen: View {
    let step: AppSession.SetupStep
    let recoveryKey: String?
    let error: String?
    let isWorking: Bool
    let writeSent: Bool
    let onContinue: (_ passphrase: String, _ confirmation: String) -> Void
    let onSaved: () -> Void
    let onBack: () -> Void
    let onShowAgain: () -> Void
    let onSave: (_ typedKey: String) -> Void
    let onOpen: () -> Void
    let onSignOut: () -> Void

    var body: some View {
        SessionSheet {
            switch step {
            case .passphrase:
                SetupPassphraseStep(error: error, isWorking: isWorking, onContinue: onContinue, onSignOut: onSignOut)
            case .recoveryKey:
                SetupKeyStep(recoveryKey: recoveryKey ?? "", error: error, canGoBack: !writeSent && !isWorking, onSaved: onSaved, onBack: onBack)
            case .confirmRecoveryKey:
                SetupConfirmKeyStep(
                    recoveryKey: recoveryKey ?? "",
                    error: error,
                    isWorking: isWorking,
                    canGoBack: !writeSent && !isWorking,
                    onSave: onSave,
                    onShowAgain: onShowAgain,
                    onBack: onBack
                )
            case .done:
                SetupDoneStep(isWorking: isWorking, onOpen: onOpen)
            }
        }
    }
}

private struct StepLabel: View {
    let step: Int

    var body: some View {
        Text(SetupCopy.stepLabel(step))
            .font(SessionFonts.label)
            .foregroundStyle(Theme.textTertiary)
            .padding(.bottom, 8)
    }
}

/// Step 1. The web also offers a generated six-word passphrase; the phone asks for the
/// reader's own (see the PR for why).
struct SetupPassphraseStep: View {
    let error: String?
    let isWorking: Bool
    let onContinue: (_ passphrase: String, _ confirmation: String) -> Void
    let onSignOut: () -> Void

    @State private var passphrase: String
    @State private var confirmation: String
    @FocusState private var focus: Field?

    private enum Field { case passphrase, confirmation }

    /// The initial texts are for the debug gallery only.
    init(
        error: String?,
        isWorking: Bool,
        onContinue: @escaping (_ passphrase: String, _ confirmation: String) -> Void,
        onSignOut: @escaping () -> Void,
        initialPassphrase: String = "",
        initialConfirmation: String = ""
    ) {
        self.error = error
        self.isWorking = isWorking
        self.onContinue = onContinue
        self.onSignOut = onSignOut
        _passphrase = State(initialValue: initialPassphrase)
        _confirmation = State(initialValue: initialConfirmation)
    }

    var body: some View {
        StepLabel(step: 1)
        SessionTitle(text: SetupCopy.passphraseTitle)
            .padding(.bottom, 8)
        SessionBody(text: SetupCopy.passphraseBody)
            .padding(.bottom, 24)

        SessionField(label: SetupCopy.passphraseLabel) {
            SecureField(
                SetupCopy.passphrasePlaceholder,
                text: $passphrase,
                prompt: Text(SetupCopy.passphrasePlaceholder).foregroundStyle(Theme.textPlaceholder)
            )
            .textContentType(.newPassword)
            .submitLabel(.next)
            .focused($focus, equals: .passphrase)
            .disabled(isWorking)
            .onSubmit { focus = .confirmation }
        }
        .padding(.bottom, 8)
        if let strength = PassphrasePolicy.strength(of: passphrase) {
            StrengthMeter(strength: strength)
                .padding(.bottom, 16)
        } else {
            Spacer().frame(height: 8)
        }

        SessionField(label: SetupCopy.confirmLabel) {
            SecureField(
                SetupCopy.confirmPlaceholder,
                text: $confirmation,
                prompt: Text(SetupCopy.confirmPlaceholder).foregroundStyle(Theme.textPlaceholder)
            )
            .textContentType(.newPassword)
            .submitLabel(.go)
            .focused($focus, equals: .confirmation)
            .disabled(isWorking)
            .onSubmit(submit)
        }
        .padding(.bottom, 6)
        if !confirmation.isEmpty, !passphrase.utf16.elementsEqual(confirmation.utf16) {
            Text(SetupCopy.notMatchingYet)
                .font(SessionFonts.notice)
                .foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 6)
        }

        Text(SetupCopy.tagsNotice)
            .font(SessionFonts.notice)
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 10)

        if let error {
            SessionNotice(text: error)
                .padding(.bottom, 16)
        }

        SessionPrimaryButton(
            title: isWorking ? SetupCopy.preparing : SetupCopy.continueButton,
            isBusy: isWorking,
            isEnabled: canSubmit,
            action: submit
        )
        .padding(.bottom, 8)
        SessionQuietButton(title: "Sign out") {
            guard !isWorking else { return }
            passphrase = ""
            confirmation = ""
            onSignOut()
        }
    }

    /// As on the web: Continue only once the passphrase passes and the two match.
    private var canSubmit: Bool {
        !isWorking && PassphrasePolicy.validate(passphrase) == nil && passphrase.utf16.elementsEqual(confirmation.utf16)
    }

    private func submit() {
        guard canSubmit else { return }
        let typed = passphrase
        let confirmed = confirmation
        passphrase = ""
        confirmation = ""
        focus = nil
        onContinue(typed, confirmed)
    }
}

/// "Strength: Good" and four bars, as on the web.
private struct StrengthMeter: View {
    let strength: PassphrasePolicy.Strength

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SetupCopy.strength(strength.label.rawValue))
                .font(SessionFonts.notice)
                .foregroundStyle(textColor)
            HStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(index < strength.score ? barColor : Theme.glassBorder)
                        .frame(height: 4)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var barColor: Color {
        switch strength.label {
        case .tooShort, .weak: Theme.destructive
        case .fair: Theme.accent
        case .good, .strong: Theme.ctaBg
        }
    }

    private var textColor: Color {
        strength.label == .fair ? Theme.accentText : barColor
    }
}

/// Step 2: the key, shown once.
struct SetupKeyStep: View {
    let recoveryKey: String
    let error: String?
    let canGoBack: Bool
    let onSaved: () -> Void
    let onBack: () -> Void

    @State private var copied = false

    var body: some View {
        StepLabel(step: 2)
        SessionTitle(text: SetupCopy.keyTitle)
            .padding(.bottom, 8)
        SessionBody(text: SetupCopy.keyBody)
            .padding(.bottom, 16)

        Text(recoveryKey)
            .font(.system(.body, design: .monospaced))
            .tracking(1)
            .lineSpacing(6)
            .foregroundStyle(Theme.textPrimary)
            .textSelection(.enabled)
            .privacySensitive()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.bgPrimary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
            .accessibilityLabel(SetupCopy.keyLabel)
            .padding(.bottom, 12)

        HStack(spacing: 8) {
            SetupSecondaryButton(title: copied ? SetupCopy.copied : SetupCopy.copy) {
                // This device only, and gone after two minutes.
                UIPasteboard.general.setItems(
                    [[UTType.plainText.identifier: recoveryKey]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
                )
                copied = true
            }
            ShareLink(item: SetupCopy.kitText(recoveryKey: recoveryKey)) {
                SetupSecondaryLabel(title: SetupCopy.share)
            }
            .buttonStyle(.plain)
        }
        .padding(.bottom, 16)

        if let error {
            SessionNotice(text: error)
                .padding(.bottom, 16)
        }

        SessionPrimaryButton(title: SetupCopy.saved, action: onSaved)
            .padding(.bottom, 8)
        if canGoBack {
            SessionQuietButton(title: SetupCopy.back, action: onBack)
        }
    }
}

/// Step 2: the key typed back. Saving sends the one write.
struct SetupConfirmKeyStep: View {
    let recoveryKey: String
    let error: String?
    let isWorking: Bool
    let canGoBack: Bool
    let onSave: (_ typedKey: String) -> Void
    let onShowAgain: () -> Void
    let onBack: () -> Void

    @State private var typed = ""
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        StepLabel(step: 2)
        SessionTitle(text: SetupCopy.confirmKeyTitle)
            .padding(.bottom, 8)
        SessionBody(text: SetupCopy.confirmKeyBody)
            .padding(.bottom, 24)

        SessionField(label: SetupCopy.keyLabel) {
            TextField("", text: $typed)
                .font(.system(.body, design: .monospaced))
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .privacySensitive()
                .submitLabel(.go)
                .focused($focused)
                .disabled(isWorking)
                .onSubmit(submit)
        }
        .padding(.bottom, 6)
        .onAppear { focused = true }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { typed = "" }
        }
        if !typed.isEmpty, !matches {
            Text(SetupCopy.keyNotMatchingYet)
                .font(SessionFonts.notice)
                .foregroundStyle(Theme.textTertiary)
                .padding(.bottom, 6)
        }

        if let error {
            SessionNotice(text: error)
                .padding(.vertical, 10)
        }

        SessionPrimaryButton(
            title: isWorking ? SetupCopy.savingKey : SetupCopy.saveKey,
            isBusy: isWorking,
            isEnabled: matches,
            action: submit
        )
        .padding(.top, 10)
        .padding(.bottom, 8)
        SessionQuietButton(title: SetupCopy.showAgain) {
            guard !isWorking else { return }
            typed = ""
            onShowAgain()
        }
        if canGoBack {
            SessionQuietButton(title: SetupCopy.back) {
                typed = ""
                onBack()
            }
        }
    }

    private var matches: Bool { RecoveryKey.textsMatch(typed, recoveryKey) }

    private func submit() {
        guard matches, !isWorking else { return }
        let key = typed
        focused = false
        onSave(key)
        typed = ""
    }
}

/// Step 3.
struct SetupDoneStep: View {
    let isWorking: Bool
    let onOpen: () -> Void

    var body: some View {
        StepLabel(step: 3)
        SessionTitle(text: SetupCopy.doneTitle)
            .padding(.bottom, 8)
        SessionBody(text: SetupCopy.doneBody)
            .padding(.bottom, 24)
        SessionPrimaryButton(title: SetupCopy.open, isEnabled: !isWorking, action: onOpen)
    }
}

/// The outlined button beside another, as the web's Copy and Print.
private struct SetupSecondaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { SetupSecondaryLabel(title: title) }
            .buttonStyle(.plain)
    }
}

private struct SetupSecondaryLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(SessionFonts.button)
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Theme.bgPrimary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
            .contentShape(Rectangle())
    }
}
