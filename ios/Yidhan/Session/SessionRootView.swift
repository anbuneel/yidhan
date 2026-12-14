import SwiftUI
import YidhanCore

/// Shows the screen `AppSession` is on, and tells it when the app goes to the background
/// and comes back, for auto-lock.
struct SessionRootView: View {
    let session: AppSession

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        content
            .task { await session.start() }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background: session.didEnterBackground()
                case .active: session.didBecomeActive()
                default: break
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch session.screen {
        case .notConfigured:
            NotConfiguredScreen()
        case .starting:
            LogoScreen()
        case .signIn:
            SignInScreen(error: session.signInError, isWorking: session.isWorking) { email, password in
                Task { await session.signIn(email: email, password: password) }
            }
        case .needsWebSetup:
            NeedsWebSetupScreen { Task { await session.signOut() } }
        case .locked:
            // Ticks once a second so a lockout counts down and clears on its own.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                UnlockScreen(
                    notice: session.unlockNoticeText,
                    lockoutSeconds: session.lockoutSecondsRemaining,
                    isWorking: session.isWorking,
                    usesRecoveryKey: session.unlockMethod == .recoveryKey,
                    hasRecoveryKey: session.hasRecoveryKey,
                    onUnlock: { passphrase in Task { await session.unlock(passphrase: passphrase) } },
                    onUseRecoveryKey: { session.useRecoveryKey() },
                    onUsePassphrase: { session.usePassphrase() },
                    onRecoveryKey: { recoveryKey in Task { await session.unlock(recoveryKey: recoveryKey) } },
                    onSignOut: { Task { await session.signOut() } }
                )
            }
        case .newPassphrase:
            NewPassphraseScreen(
                error: session.newPassphraseError,
                isWorking: session.isWorking,
                onSave: { passphrase, confirmation in
                    Task { await session.saveNewPassphrase(passphrase, confirmation: confirmation) }
                },
                onCancel: { session.cancelRecovery() }
            )
        case .unlocked:
            UnlockedPlaceholderScreen(
                onLock: { session.lock() },
                onSignOut: { Task { await session.signOut() } }
            )
        }
    }
}
