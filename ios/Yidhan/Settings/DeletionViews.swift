import SwiftUI
import YidhanCore

// Account deletion (169-5), after the web's `LettingGoModal.tsx`, `ReAuthModal.tsx` and
// `WelcomeBackPrompt.tsx`. The password and the code live only in the confirm step's
// @State, are taken out once on Confirm and cleared at that moment.

/// The settings section: the status, and "Let go of Yidhan" or "Stay".
struct DeletionSection: View {
    let deletion: AccountDeletionModel
    let now: Date

    var body: some View {
        Section {
            switch deletion.status {
            case .pending(let request):
                VStack(alignment: .leading, spacing: 6) {
                    Text(DeletionCopy.setToBeDeleted)
                        .font(SessionFonts.field)
                        .foregroundStyle(Theme.textPrimary)
                    Text(DeletionCopy.deletedIn(days: request.daysRemaining(now: now)))
                        .font(SessionFonts.notice)
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.vertical, 4)
                .listRowBackground(Theme.bgPrimary)
                Button {
                    Task { await deletion.stay() }
                } label: {
                    Text(deletion.isWorking ? DeletionCopy.staying : DeletionCopy.stay)
                        .font(SessionFonts.button)
                        .foregroundStyle(Theme.accentText)
                }
                .disabled(deletion.isWorking)
                .listRowBackground(Theme.bgPrimary)
            case .loading where deletion.step == nil:
                HStack(spacing: 12) {
                    ProgressView()
                    Text(DeletionCopy.checking)
                        .font(SessionFonts.body)
                        .foregroundStyle(Theme.textSecondary)
                }
                .listRowBackground(Theme.bgPrimary)
            default:
                Button {
                    Task { await deletion.begin() }
                } label: {
                    HStack {
                        Text(DeletionCopy.letGoLink)
                            .font(SessionFonts.field)
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        if deletion.isWorking && deletion.step == nil {
                            ProgressView()
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                }
                .disabled(deletion.isWorking)
                .listRowBackground(Theme.bgPrimary)
            }
            if deletion.step == nil, let error = deletion.error {
                SessionNotice(text: error)
                    .listRowBackground(Theme.bgPrimary)
            } else if deletion.status == .unavailable {
                Text(DeletionCopy.statusUnavailable)
                    .font(SessionFonts.notice)
                    .foregroundStyle(Theme.textTertiary)
                    .listRowBackground(Theme.bgPrimary)
            }
        } header: {
            Text(DeletionCopy.section)
                .font(LibraryFonts.chapter)
                .foregroundStyle(Theme.textSecondary)
                .textCase(nil)
        } footer: {
            if case .pending = deletion.status {
                EmptyView()
            } else {
                Text(DeletionCopy.readyToMoveOn)
                    .font(SessionFonts.notice)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }
}

/// "Letting go", then "Confirm it's you". Shown as a sheet over settings.
struct LettingGoSheet: View {
    let deletion: AccountDeletionModel

    var body: some View {
        SessionSheet {
            switch deletion.step {
            case .explain(let releaseDate):
                LettingGoStep(
                    date: DeletionCopy.date(releaseDate),
                    onCancel: { deletion.close() },
                    onLetGo: { deletion.continueToConfirm() }
                )
            case .confirm(let identity, let codeSent):
                ReauthStep(
                    identity: identity,
                    codeSent: codeSent,
                    error: deletion.error,
                    isWorking: deletion.isWorking,
                    onSendCode: { Task { await deletion.sendCode() } },
                    onConfirm: { secret in Task { await deletion.confirm(secret: secret) } },
                    onCancel: { deletion.close() }
                )
            case nil:
                EmptyView()
            }
        }
        .interactiveDismissDisabled(deletion.isWorking)
        .privacyCover()
    }
}

struct LettingGoStep: View {
    let date: String
    let onCancel: () -> Void
    let onLetGo: () -> Void

    var body: some View {
        SessionTitle(text: DeletionCopy.title)
            .italic()
            .padding(.bottom, 16)
        Text(DeletionCopy.willBeDeleted(on: date))
            .font(SessionFonts.field)
            .foregroundStyle(Theme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 8)
        SessionBody(text: DeletionCopy.explanation)
            .padding(.bottom, 20)

        VStack(alignment: .leading, spacing: 4) {
            Text(DeletionCopy.keepsakesTitle)
                .font(SessionFonts.notice)
                .foregroundStyle(Theme.textPrimary)
            Text(DeletionCopy.keepsakesBody)
                .font(SessionFonts.notice)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgPrimary, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
        .padding(.bottom, 24)

        DestructiveButton(title: DeletionCopy.letGo, action: onLetGo)
            .padding(.bottom, 8)
        SessionQuietButton(title: DeletionCopy.cancel, action: onCancel)
    }
}

/// "Confirm it's you": the password, or Send code and then the code.
struct ReauthStep: View {
    let identity: DeletionIdentity
    let codeSent: Bool
    let error: String?
    let isWorking: Bool
    let onSendCode: () -> Void
    let onConfirm: (_ secret: String) -> Void
    let onCancel: () -> Void

    @State private var secret = ""
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    private var usesCode: Bool {
        if case .emailCode = identity.method { return true }
        return false
    }

    var body: some View {
        SessionTitle(text: DeletionCopy.reauthTitle)
            .italic()
            .padding(.bottom, 8)
        SessionBody(text: DeletionCopy.reauthBody)
            .padding(.bottom, 12)
        if case .emailCode(let provider) = identity.method {
            SessionBody(text: DeletionCopy.codeBody(providerLabel: provider, email: identity.email))
                .padding(.bottom, 12)
        }

        if !usesCode || codeSent {
            SessionField(label: usesCode ? DeletionCopy.codeLabel : DeletionCopy.passwordLabel) {
                Group {
                    if usesCode {
                        TextField(
                            DeletionCopy.codePlaceholder,
                            text: $secret,
                            prompt: Text(DeletionCopy.codePlaceholder).foregroundStyle(Theme.textPlaceholder)
                        )
                        .textContentType(.oneTimeCode)
                        .keyboardType(.numberPad)
                    } else {
                        SecureField(
                            DeletionCopy.passwordPlaceholder,
                            text: $secret,
                            prompt: Text(DeletionCopy.passwordPlaceholder).foregroundStyle(Theme.textPlaceholder)
                        )
                        .textContentType(.password)
                    }
                }
                .submitLabel(.go)
                .focused($focused)
                .disabled(isWorking)
                .onSubmit(confirm)
            }
            .padding(.bottom, 12)
            .onAppear { focused = true }
        }

        if let error {
            SessionNotice(text: error)
                .padding(.bottom, 12)
        }

        if usesCode && !codeSent {
            SessionPrimaryButton(title: isWorking ? DeletionCopy.verifying : DeletionCopy.sendCode, isBusy: isWorking, action: onSendCode)
                .padding(.bottom, 8)
        } else {
            SessionPrimaryButton(title: isWorking ? DeletionCopy.verifying : DeletionCopy.confirm, isBusy: isWorking, action: confirm)
                .padding(.bottom, 8)
        }
        SessionQuietButton(title: DeletionCopy.cancel) {
            guard !isWorking else { return }
            secret = ""
            onCancel()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { secret = "" }
        }
    }

    private func confirm() {
        guard !isWorking else { return }
        let typed = secret
        secret = ""
        focused = false
        onConfirm(typed)
    }
}

/// "Welcome back", over the app after a sign-in finds a pending request.
struct WelcomeBackScreen: View {
    let request: AccountDeletionStatus
    let now: Date
    let error: String?
    let isWorking: Bool
    let onStay: () -> Void
    let onContinue: () -> Void

    var body: some View {
        SessionSheet {
            SessionTitle(text: DeletionCopy.welcomeBackTitle)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
            Text(DeletionCopy.setToBeDeleted)
                .font(SessionFonts.body)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 6)
            Text(DeletionCopy.deletedIn(days: request.daysRemaining(now: now)))
                .font(SessionFonts.body)
                .foregroundStyle(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 28)
            if let error {
                SessionNotice(text: error)
                    .padding(.bottom, 12)
            }
            SessionPrimaryButton(title: isWorking ? DeletionCopy.staying : DeletionCopy.stay, isBusy: isWorking, action: onStay)
                .padding(.bottom, 8)
            SessionQuietButton(title: DeletionCopy.continueLettingGo) {
                guard !isWorking else { return }
                onContinue()
            }
        }
    }
}

/// A short line at the top of the screen: the farewell after a request, or "Welcome
/// home" after Stay. Tap to hide. `expire` hides it after a few seconds; the timing
/// rule lives in `AccountDeletionModel.expireBanner`, where it is tested: a cancelled
/// wait or a newer banner hides nothing.
struct DeletionBanner: View {
    let text: String
    let onDismiss: () -> Void
    var expire: () async -> Void = {}

    var body: some View {
        Text(text)
            .font(SessionFonts.notice)
            .foregroundStyle(Theme.textPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 440)
            .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.glassBorder))
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .onTapGesture(perform: onDismiss)
            .accessibilityAddTraits(.isStaticText)
            .task(id: text) { await expire() }
    }
}

/// The destructive button, as the web's "Let go" (`--color-destructive`).
private struct DestructiveButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(SessionFonts.button)
                .foregroundStyle(Theme.destructiveText)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Theme.destructive, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}
