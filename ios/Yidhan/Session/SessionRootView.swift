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
                    onUnlock: { passphrase in Task { await session.unlock(passphrase: passphrase) } },
                    onSignOut: { Task { await session.signOut() } }
                )
            }
        case .unlocked:
            UnlockedPlaceholderScreen(
                onLock: { session.lock() },
                onSignOut: { Task { await session.signOut() } }
            )
        }
    }
}
