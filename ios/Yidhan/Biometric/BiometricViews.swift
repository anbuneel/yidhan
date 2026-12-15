import SwiftUI
import YidhanCore

/// "Unlock with Face ID" on the unlock screen. Outlined, so the passphrase form's filled
/// button stays the one filled button on the screen (`DESIGN.md`).
struct BiometricUnlockButton: View {
    let kind: BiometricKind
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        Button {
            guard !isWorking else { return }
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: Self.symbol(kind))
                    .font(.system(size: 18, weight: .regular))
                Text(isWorking ? BiometricCopy.unlockButtonBusy : BiometricCopy.unlockButton(kind))
            }
            .font(SessionFonts.button)
            .foregroundStyle(Theme.accentText)
            .frame(maxWidth: .infinity, minHeight: 46)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.inputBorder, lineWidth: 1))
            .contentShape(Rectangle())
            .opacity(isWorking ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
    }

    static func symbol(_ kind: BiometricKind) -> String {
        switch kind {
        case .faceID: "faceid"
        case .touchID: "touchid"
        case .opticID: "opticid"
        }
    }
}

/// What the settings row needs from the session. Set by `SessionRootView` in the
/// environment, so the settings screen carries one row and no new init argument.
struct BiometricSettingModel: Sendable {
    let state: BiometricSettingState
    let setOn: @MainActor @Sendable (Bool) -> Void
}

private struct BiometricSettingKey: EnvironmentKey {
    static let defaultValue: BiometricSettingModel? = nil
}

extension EnvironmentValues {
    var biometricSetting: BiometricSettingModel? {
        get { self[BiometricSettingKey.self] }
        set { self[BiometricSettingKey.self] = newValue }
    }
}

/// "Unlock with Face ID", a switch in the "On this device" section, off by default.
/// Shows nothing when no biometric support is attached (the debug galleries).
struct BiometricSettingRow: View {
    @Environment(\.biometricSetting) private var model

    var body: some View {
        if let model {
            let state = model.state
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(get: { state.isOn }, set: { model.setOn($0) })) {
                    HStack(spacing: 8) {
                        Text(BiometricCopy.settingTitle(state.kind))
                            .font(SessionFonts.field)
                            .foregroundStyle(Theme.textPrimary)
                        if state.isWorking { ProgressView() }
                    }
                }
                .tint(Theme.accent)
                .disabled(state.isWorking)
                Text(BiometricCopy.settingHint(state.kind))
                    .font(SessionFonts.notice)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = state.note {
                    SessionNotice(text: note)
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(Theme.cardBg)
        }
    }
}

/// While Face ID starts by itself: the launch logo, so the passphrase form does not
/// flash before the prompt. If the prompt has not covered it after a moment, the Face ID
/// button and "Use your passphrase" fade in, so the screen is never a dead end.
struct BiometricWaitScreen: View {
    let kind: BiometricKind
    let isWorking: Bool
    let onBiometric: () -> Void
    let onUsePassphrase: () -> Void

    @State private var showsChoices = false

    var body: some View {
        ZStack {
            Theme.bgPrimary.ignoresSafeArea()
            LogoMark()
                .frame(width: 120, height: 120)
                .accessibilityLabel(UnlockCopy.title)
            VStack(spacing: 8) {
                Spacer()
                BiometricUnlockButton(kind: kind, isWorking: isWorking, action: onBiometric)
                SessionQuietButton(title: UnlockCopy.usePassphrase, action: onUsePassphrase)
                    .accessibilityIdentifier("unlock-use-passphrase")
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
            .opacity(showsChoices ? 1 : 0)
            .allowsHitTesting(showsChoices)
            .accessibilityHidden(!showsChoices)
        }
        .task {
            try? await Task.sleep(for: .seconds(Self.choicesDelay))
            withAnimation(.easeIn(duration: 0.3)) { showsChoices = true }
        }
    }

    /// Long enough for the prompt to cover the logo when it starts; short enough that a
    /// prompt that never comes does not leave the reader waiting.
    static let choicesDelay = 1.5
}
