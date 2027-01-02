import SwiftUI
import YidhanCore

// A recovery key for an open vault (item 185), after the web's `RecoveryKeyKit.tsx`,
// `RecoveryKeySettings.tsx` and `RecoveryKeyReminder.tsx`: the sheet, its row in Settings and
// the library's line. The key comes from `RecoveryKitModel`, which clears it on every way out.
// The steps that show it and check it are setup's (`SetupScreens.swift`).

/// The sheet: the key shown, typed back, saved. A swipe does not close it, so a key is never
/// put away by accident.
struct RecoveryKitSheet: View {
    let kit: RecoveryKitModel

    var body: some View {
        SessionSheet {
            switch kit.step {
            case .closed:
                EmptyView()
            case .preparing:
                SessionTitle(text: RecoveryKitCopy.title)
                    .padding(.bottom, 8)
                SessionBody(text: RecoveryKitCopy.preparing)
                    .padding(.bottom, 24)
            case .failed:
                SessionTitle(text: RecoveryKitCopy.title)
                    .padding(.bottom, 16)
                if let error = kit.error {
                    SessionNotice(text: error)
                        .padding(.bottom, 16)
                }
                if kit.canTryAgain {
                    SessionPrimaryButton(title: RecoveryKitCopy.tryAgain) { Task { await kit.tryAgain() } }
                        .padding(.bottom, 8)
                }
            case .show:
                replacesLine
                SetupKeyStep(recoveryKey: kit.recoveryKey ?? "", error: kit.error, canGoBack: false, onSaved: { kit.keySaved() }, onBack: {})
            case .confirm, .saving:
                replacesLine
                SetupConfirmKeyStep(
                    recoveryKey: kit.recoveryKey ?? "",
                    error: kit.error,
                    isWorking: kit.step == .saving,
                    canGoBack: false,
                    onSave: { typed in Task { await kit.save(typed: typed) } },
                    onShowAgain: { kit.showAgain() },
                    onBack: {}
                )
            }
            if kit.step != .saving, kit.step != .closed {
                SessionQuietButton(title: RecoveryKitCopy.cancel) { kit.close() }
            }
        }
        .interactiveDismissDisabled()
        // The App Switcher snapshot must not show this sheet either.
        .privacyCover()
    }

    @ViewBuilder private var replacesLine: some View {
        if kit.replacesKey {
            Text(RecoveryKitCopy.replaces)
                .hintStyle()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)
        }
    }
}

extension View {
    /// The sheet, over the screen it was opened from only.
    func recoveryKitSheet(_ kit: RecoveryKitModel?, from place: RecoveryKitModel.Place, settings: AppSettings) -> some View {
        sheet(isPresented: Binding(get: { kit?.place == place }, set: { shown in if !shown { kit?.close() } })) {
            if let kit {
                RecoveryKitSheet(kit: kit)
                    .appearance(settings)
            }
        }
    }
}

/// What the settings row shows and does. Read through the environment, as the Face ID row is.
struct RecoveryKeySettingModel {
    let state: RecoveryKeyState
    let isOutdated: Bool
    let kit: RecoveryKitModel
    let refresh: () async -> Void
}

extension EnvironmentValues {
    @Entry var recoveryKeySetting: RecoveryKeySettingModel?
}

/// "Recovery key" in Settings: whether there is one, and the way to make one.
struct RecoveryKeySection: View {
    @Environment(\.recoveryKeySetting) private var model

    var body: some View {
        if let model {
            Section {
                if let action = RecoveryKitCopy.action(model.state, isOutdated: model.isOutdated) {
                    Button {
                        Task { await model.kit.open(from: .settings) }
                    } label: {
                        Text(action)
                            .font(SessionFonts.field)
                            .foregroundStyle(Theme.accentText)
                    }
                    .accessibilityIdentifier("settings-recovery-key")
                    .listRowBackground(Theme.bgPrimary)
                }
            } header: {
                Text(RecoveryKitCopy.settingsTitle)
                    .font(LibraryFonts.chapter)
                    .foregroundStyle(Theme.textSecondary)
                    .textCase(nil)
            } footer: {
                Text(RecoveryKitCopy.status(model.state, isOutdated: model.isOutdated, wasSaved: model.kit.savedKey))
                    .hintStyle()
            }
        }
    }
}

/// The library's line for an account with no recovery key. Nil in the library: not due.
struct RecoveryReminderActions {
    let onMake: () -> Void
    let onNotNow: () -> Void
}

struct RecoveryReminderBanner: View {
    let actions: RecoveryReminderActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: RecoveryKitCopy.reminder)
                .font(LibraryFonts.hint)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            // Side by side, or one above the other when the text is too large to fit.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { buttons }
                VStack(alignment: .leading, spacing: 4) { buttons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(Theme.bgSecondary)
        // It does not scroll, so at the largest sizes it must leave room for the notes.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recovery-key-reminder")
    }

    @ViewBuilder private var buttons: some View {
        button(RecoveryKitCopy.make, color: Theme.accentText, action: actions.onMake)
        button(RecoveryKitCopy.notNow, color: Theme.textSecondary, action: actions.onNotNow)
    }

    private func button(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(LibraryFonts.hint)
                .foregroundStyle(color)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
