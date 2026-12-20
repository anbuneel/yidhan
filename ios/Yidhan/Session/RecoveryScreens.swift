import SwiftUI
import YidhanCore

// The recovery-key form and the new-passphrase screen (169-1), after the web's
// `RecoveryKeyUnlockForm.tsx` and `RecoveryPassphraseReset.tsx`.
//
// The recovery key and the new passphrase live only in each view's @State, are taken
// out once on submit and cleared at that moment, and are never put in a log, an error
// string, the pasteboard or scene storage. The recovery-key field is also cleared when
// the app leaves the foreground, so the app switcher snapshot cannot show it.

/// The recovery-key form, shown in place of the passphrase form on the unlock screen.
/// The web shows the key as typed, so this is a plain text field, with no autocorrect,
/// no suggestions and no spell check.
struct RecoveryKeyForm: View {
    let notice: String?
    let isWorking: Bool
    let onSubmit: (_ recoveryKey: String) -> Void
    let onUsePassphrase: () -> Void

    @State private var recoveryKey = ""
    @FocusState private var fieldFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        SessionField(label: RecoveryCopy.fieldLabel) {
            TextField(RecoveryCopy.placeholder, text: $recoveryKey, prompt: Text(RecoveryCopy.placeholder).foregroundStyle(Theme.textPlaceholder))
                .font(.system(.body, design: .monospaced))
                .naturalLines()
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .privacySensitive()
                .submitLabel(.go)
                .focused($fieldFocused)
                .disabled(isWorking)
                .onSubmit(submit)
        }
        .padding(.bottom, 16)
        .onAppear { fieldFocused = true }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { recoveryKey = "" }
        }

        if let notice {
            SessionNotice(text: notice)
                .padding(.bottom, 16)
        }

        SessionPrimaryButton(
            title: isWorking ? RecoveryCopy.buttonBusy : RecoveryCopy.button,
            isBusy: isWorking,
            isEnabled: canSubmit,
            action: submit
        )
        .padding(.bottom, 8)
        // Not while a lookup runs: its result would land on the passphrase form.
        SessionQuietButton(title: RecoveryCopy.usePassphrase) {
            guard !isWorking else { return }
            recoveryKey = ""
            onUsePassphrase()
        }
    }

    private var canSubmit: Bool {
        !recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isWorking
    }

    private func submit() {
        guard canSubmit else { return }
        let typed = recoveryKey
        recoveryKey = ""
        onSubmit(typed)
    }
}

/// "Choose a new passphrase", after a recovery-key unlock. The library opens only once
/// the server holds the new wrap.
struct NewPassphraseScreen: View {
    let error: String?
    let isWorking: Bool
    let onSave: (_ passphrase: String, _ confirmation: String) -> Void
    let onCancel: () -> Void

    @State private var passphrase = ""
    @State private var confirmation = ""
    @FocusState private var focus: Field?

    private enum Field { case passphrase, confirmation }

    var body: some View {
        SessionSheet {
            SessionTitle(text: RecoveryCopy.resetTitle)
                .padding(.bottom, 8)
            SessionBody(text: RecoveryCopy.resetBody)
                .padding(.bottom, 24)

            SessionField(label: RecoveryCopy.newPassphraseLabel) {
                SecureField(
                    RecoveryCopy.newPassphrasePlaceholder,
                    text: $passphrase,
                    prompt: Text(RecoveryCopy.newPassphrasePlaceholder).foregroundStyle(Theme.textPlaceholder)
                )
                .textContentType(.newPassword)
                .submitLabel(.next)
                .focused($focus, equals: .passphrase)
                .disabled(isWorking)
                .onSubmit { focus = .confirmation }
            }
            .padding(.bottom, 16)

            SessionField(label: RecoveryCopy.confirmLabel) {
                SecureField("", text: $confirmation)
                    .textContentType(.newPassword)
                    .submitLabel(.go)
                    .focused($focus, equals: .confirmation)
                    .disabled(isWorking)
                    .onSubmit(submit)
            }
            .padding(.bottom, 16)

            if let error {
                SessionNotice(text: error)
                    .padding(.bottom, 16)
            }

            SessionPrimaryButton(
                title: isWorking ? RecoveryCopy.saveButtonBusy : RecoveryCopy.saveButton,
                isBusy: isWorking,
                isEnabled: canSubmit,
                action: submit
            )
            .padding(.bottom, 8)
            SessionQuietButton(title: RecoveryCopy.cancel) {
                guard !isWorking else { return }
                passphrase = ""
                confirmation = ""
                onCancel()
            }
        }
        .onAppear { focus = .passphrase }
    }

    private var canSubmit: Bool {
        !passphrase.isEmpty && !confirmation.isEmpty && !isWorking
    }

    /// Takes both fields once and clears them before the save starts.
    private func submit() {
        guard canSubmit else { return }
        let typed = passphrase
        let confirmed = confirmation
        passphrase = ""
        confirmation = ""
        focus = nil
        onSave(typed, confirmed)
    }
}

#Preview("New passphrase, dark") {
    NewPassphraseScreen(error: RecoveryCopy.mismatch, isWorking: false, onSave: { _, _ in }, onCancel: {})
        .preferredColorScheme(.dark)
}
