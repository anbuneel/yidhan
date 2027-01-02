import SwiftUI
import UIKit
import UniformTypeIdentifiers
import YidhanCore

// New account setup on the phone (169-5), after the web's `PassphraseSetup.tsx`,
// `PassphraseCheck.tsx` and `RecoveryKeyKit.tsx`, in two steps: a passphrase, then two of the
// suggested words typed back, or for the reader's own passphrase a recovery key shown once
// and typed back. Then the library opens.
//
// The passphrase and the typed key live only in each view's @State, are taken out once
// on submit and cleared at that moment. The recovery key on screen comes from
// `AppSession.setupRecoveryKey`, which is cleared once the write is confirmed. The
// suggested passphrase comes from `AppSession.setupSuggestion`. Step 2 gets only the positions
// of the words to type, and every lock, sign-out and exit from setup clears both. Nothing here logs or stores any
// of them. Copy puts the key or the suggestion on this device's pasteboard only, for two
// minutes; Share hands the kit text to the share sheet, where the reader picks a
// password manager, Notes, Files or a printer.

/// Step 1's suggested passphrase and what it can do. `AppSession` holds the words.
struct SetupSuggestion {
    var text: String?
    var onShow: () -> Void = {}
    var onAnother: () -> Void = {}
    var onUse: () -> Void = {}
    var onClear: () -> Void = {}
}

/// The setup screen for the step the session is on.
struct SetupScreen: View {
    let step: AppSession.SetupStep
    let recoveryKey: String?
    /// Which of the six words step 2 asks for, from 0.
    var wordPositions: [Int] = []
    let error: String?
    let isWorking: Bool
    let writeSent: Bool
    var suggestion = SetupSuggestion()
    /// Non-nil when this build is below `min_ios_version`: show update-required before setup starts.
    var clientOutdated: (client: Int, min: Int)? = nil
    var isCheckingClientVersion = false
    var onCheckClientVersion: () -> Void = {}
    let onContinue: (_ passphrase: String, _ confirmation: String) -> Void
    let onSaved: () -> Void
    let onBack: () -> Void
    let onShowAgain: () -> Void
    let onSave: (_ typedKey: String) -> Void
    let onCheckWords: (_ typedWords: [String]) -> Void
    let onSignOut: () -> Void

    /// Kept here, so Back from the recovery key returns to the reader's own fields.
    @State private var typesOwn = false

    var body: some View {
        SessionSheet {
            if let outdated = clientOutdated {
                SetupUpdateRequiredStep(
                    client: outdated.client,
                    minimum: outdated.min,
                    isChecking: isCheckingClientVersion,
                    onCheckAgain: onCheckClientVersion,
                    onSignOut: onSignOut
                )
            } else {
                switch step {
                case .passphrase:
                    SetupPassphraseStep(error: error, isWorking: isWorking, suggestion: suggestion, typesOwn: $typesOwn, onContinue: onContinue, onSignOut: onSignOut)
                case .checkWords:
                    SetupCheckWordsStep(
                        positions: wordPositions,
                        error: error,
                        isWorking: isWorking,
                        canGoBack: !writeSent && !isWorking,
                        onOpen: onCheckWords,
                        onShowAgain: onBack
                    )
                case .recoveryKey:
                    StepLabel(step: 2)
                    SetupKeyStep(recoveryKey: recoveryKey ?? "", error: error, canGoBack: !writeSent && !isWorking, onSaved: onSaved, onBack: onBack)
                case .confirmRecoveryKey:
                    StepLabel(step: 2)
                    SetupConfirmKeyStep(
                        recoveryKey: recoveryKey ?? "",
                        error: error,
                        isWorking: isWorking,
                        canGoBack: !writeSent && !isWorking,
                        onSave: onSave,
                        onShowAgain: onShowAgain,
                        onBack: onBack
                    )
                }
            }
        }
    }
}

/// Shown before first-time passphrase setup when this iOS build is below `min_ios_version`.
private struct SetupUpdateRequiredStep: View {
    let client: Int
    let minimum: Int
    let isChecking: Bool
    let onCheckAgain: () -> Void
    let onSignOut: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SessionTitle(text: SyncCopy.setupUpdateRequiredTitle)
                .padding(.bottom, 8)
            SessionBody(text: SyncCopy.setupUpdateRequiredBody)
                .padding(.bottom, 16)
            Text(verbatim: SyncCopy.clientVersions(current: client, minimum: minimum))
                .hintStyle()
                .padding(.bottom, 24)
            SessionPrimaryButton(
                title: isChecking ? SyncCopy.checking : SyncCopy.checkAgain,
                isBusy: isChecking,
                isEnabled: !isChecking,
                action: onCheckAgain
            )
            .padding(.bottom, 12)
            SessionQuietButton(title: "Sign out", action: onSignOut)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("setup-client-outdated")
    }
}

private struct StepLabel: View {
    let step: Int

    var body: some View {
        Text(SetupCopy.stepLabel(step))
            .font(SessionFonts.label)
            .foregroundStyle(Theme.textSecondary)
            .padding(.bottom, 8)
    }
}

/// Step 1, as on the web: a suggested six-word passphrase first, with Copy and Another
/// one, or the reader's own, typed twice.
struct SetupPassphraseStep: View {
    let error: String?
    let isWorking: Bool
    let suggestion: SetupSuggestion
    let onContinue: (_ passphrase: String, _ confirmation: String) -> Void
    let onSignOut: () -> Void

    @State private var passphrase: String
    @State private var confirmation: String
    @Binding private var typesOwn: Bool
    @State private var copied = false
    /// Puts "Copied" back to "Copy" after two seconds. One at a time: a new Copy cancels
    /// the last one's.
    @State private var copiedReset: Task<Void, Never>?
    @FocusState private var focus: Field?

    private enum Field { case passphrase, confirmation }

    /// The initial texts are for the debug gallery only.
    init(
        error: String?,
        isWorking: Bool,
        suggestion: SetupSuggestion = SetupSuggestion(),
        typesOwn: Binding<Bool>,
        onContinue: @escaping (_ passphrase: String, _ confirmation: String) -> Void,
        onSignOut: @escaping () -> Void,
        initialPassphrase: String = "",
        initialConfirmation: String = ""
    ) {
        self.error = error
        self.isWorking = isWorking
        self.suggestion = suggestion
        self.onContinue = onContinue
        self.onSignOut = onSignOut
        _passphrase = State(initialValue: initialPassphrase)
        _confirmation = State(initialValue: initialConfirmation)
        _typesOwn = typesOwn
    }

    /// With no word list (a broken build) there is nothing to suggest.
    private var showsOwn: Bool { typesOwn || PassphraseSuggestion.words.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StepLabel(step: 1)
            SessionTitle(text: showsOwn ? SetupCopy.ownTitle : SetupCopy.suggestedTitle)
                .padding(.bottom, 8)
            SessionBody(text: showsOwn ? SetupCopy.ownBody : SetupCopy.suggestedBody)
                .padding(.bottom, 24)

            if showsOwn {
                ownFields
            } else {
                suggested
            }

            Text(SetupCopy.tagsNotice)
                .hintStyle()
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
        // A suggestion whenever step 1 shows one and has none: on arrival, after an
        // auto-lock cleared it, and after a failed Continue. Leaving the step puts it
        // away; switching to "Type my own" keeps it, as on the web.
        .onChange(of: needsSuggestion, initial: true) { _, needs in
            if needs { suggestion.onShow() }
        }
        .onDisappear { suggestion.onClear() }
    }

    private var needsSuggestion: Bool { !showsOwn && suggestion.text == nil && !isWorking }

    /// The six words.
    @ViewBuilder private var suggested: some View {
        Text(suggestion.text ?? " ")
            .font(.system(.body, design: .monospaced))
            .naturalLines()
            .lineSpacing(6)
            .foregroundStyle(Theme.textPrimary)
            // No text selection: the system's Copy would put it on the general
            // pasteboard with no expiry. The Copy button is the only way out.
            .privacySensitive()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.bgPrimary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
            .accessibilityLabel(SetupCopy.suggestionLabel)
            .accessibilityValue(suggestion.text.map { $0.replacingOccurrences(of: "-", with: " ") } ?? "")
            .padding(.bottom, 12)

        // Side by side, or one above the other when the text is too large to fit.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { suggestionButtons }
            VStack(spacing: 8) { suggestionButtons }
        }
        .disabled(isWorking)
        .padding(.bottom, 4)
        SessionQuietButton(title: SetupCopy.typeOwn) {
            guard !isWorking else { return }
            typesOwn = true
        }
    }

    /// Copy and Another one.
    @ViewBuilder private var suggestionButtons: some View {
        SetupSecondaryButton(title: copied ? SetupCopy.copied : SetupCopy.copy) {
            guard !isWorking, let text = suggestion.text else { return }
            copyOnThisDeviceOnly(text)
            copied = true
            // The web shows "Copied" for two seconds.
            copiedReset?.cancel()
            copiedReset = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                copied = false
            }
        }
        SetupSecondaryButton(title: SetupCopy.anotherSuggestion) {
            guard !isWorking else { return }
            copiedReset?.cancel()
            copied = false
            suggestion.onAnother()
        }
    }

    /// "Type my own instead": the passphrase and its confirmation.
    @ViewBuilder private var ownFields: some View {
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
                .hintStyle()
                .padding(.bottom, 6)
        }
        if !PassphraseSuggestion.words.isEmpty {
            SessionQuietButton(title: SetupCopy.useSuggestion) {
                guard !isWorking else { return }
                passphrase = ""
                confirmation = ""
                focus = nil
                typesOwn = false
            }
        }
    }

    /// As on the web: with the suggestion, Continue whenever there is one; with the
    /// reader's own, once it passes and the two match.
    private var canSubmit: Bool {
        guard !isWorking else { return false }
        if !showsOwn { return suggestion.text != nil }
        return PassphrasePolicy.validate(passphrase) == nil && passphrase.utf16.elementsEqual(confirmation.utf16)
    }

    private func submit() {
        guard canSubmit else { return }
        if !showsOwn {
            copied = false
            suggestion.onUse()
            return
        }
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

/// The key, shown once: step 2 of setup, and a key made later (`RecoveryKitSheet`).
struct SetupKeyStep: View {
    let recoveryKey: String
    let error: String?
    let canGoBack: Bool
    let onSaved: () -> Void
    let onBack: () -> Void

    @State private var copied = false

    var body: some View {
        SessionTitle(text: SetupCopy.keyTitle)
            .padding(.bottom, 8)
        SessionBody(text: SetupCopy.keyBody)
            .padding(.bottom, 16)

        Text(recoveryKey)
            .font(.system(.body, design: .monospaced))
            .naturalLines()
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
            .accessibilityValue(recoveryKey)
            .padding(.bottom, 12)

        HStack(spacing: 8) {
            SetupSecondaryButton(title: copied ? SetupCopy.copied : SetupCopy.copy) {
                copyOnThisDeviceOnly(recoveryKey)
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

/// The key typed back. Saving sends the one write.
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
        SessionTitle(text: SetupCopy.confirmKeyTitle)
            .padding(.bottom, 8)
        SessionBody(text: SetupCopy.confirmKeyBody)
            .padding(.bottom, 24)

        SessionField(label: SetupCopy.keyLabel) {
            TextField("", text: $typed)
                .font(.system(.body, design: .monospaced))
                .naturalLines()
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
                .hintStyle()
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

/// Step 2 for the suggested passphrase: two of its words typed back. Opening the notes sends
/// the one write.
struct SetupCheckWordsStep: View {
    let positions: [Int]
    let error: String?
    let isWorking: Bool
    let canGoBack: Bool
    let onOpen: (_ typedWords: [String]) -> Void
    let onShowAgain: () -> Void

    /// Kept while the app is away: the reader may be looking the words up in a password
    /// manager. The privacy cover hides them in the App Switcher.
    @State private var typed = ["", ""]
    /// Typing again puts an old error away, as on the web.
    @State private var editedSinceError = false
    @FocusState private var focus: Int?

    var body: some View {
        StepLabel(step: 2)
        SessionTitle(text: SetupCopy.checkTitle)
            .padding(.bottom, 8)
        SessionBody(text: SetupCopy.checkBody)
            .padding(.bottom, 24)

        ForEach(Array(positions.prefix(typed.count).enumerated()), id: \.element) { index, position in
            SessionField(label: SetupCopy.wordLabel(position)) {
                TextField("", text: $typed[index])
                    .font(.system(.body, design: .monospaced))
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
                    .submitLabel(index == 0 ? .next : .go)
                    .focused($focus, equals: index)
                    .disabled(isWorking)
                    .onSubmit { if index == 0 { focus = 1 } else { submit() } }
                    .accessibilityLabel(SetupCopy.wordLabel(position))
                    .accessibilityIdentifier("setup-word-\(index)")
            }
            .padding(.bottom, 16)
        }
        .onAppear { focus = 0 }
        .onChange(of: typed) { editedSinceError = true }

        if let error, !editedSinceError {
            SessionNotice(text: error)
                .padding(.bottom, 16)
        }

        SessionPrimaryButton(
            title: isWorking ? SetupCopy.opening : SetupCopy.open,
            isBusy: isWorking,
            isEnabled: canSubmit,
            action: submit
        )
        .padding(.bottom, 8)
        if canGoBack {
            SessionQuietButton(title: SetupCopy.showWordsAgain, action: onShowAgain)
        }
    }

    private var canSubmit: Bool {
        !isWorking && typed.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func submit() {
        guard canSubmit else { return }
        editedSinceError = false
        onOpen(typed)
    }
}

/// The one pasteboard write in setup, for the recovery key and the suggested passphrase:
/// this device only (no Universal Clipboard), and gone after two minutes.
private func copyOnThisDeviceOnly(_ secret: String) {
    UIPasteboard.general.setItems(
        [[UTType.plainText.identifier: secret]],
        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)]
    )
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
