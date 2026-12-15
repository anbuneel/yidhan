#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only way to show the Face ID states, and to drive the real Keychain item on
/// the simulator. Compiled out of release builds.
///
///     xcrun simctl launch booted com.yidhan.app -BiometricGallery unlock-offered
///
/// Screens: settings-off, settings-on, settings-working, settings-no-passcode,
/// settings-offline, settings-not-confirmed, unlock-offered, unlock-working,
/// unlock-not-recognised (the fallback after a failed match), unlock-stale (the stored
/// key was out of date), unlock-changed (the biometric set changed), unlock-locked-out.
///
/// Self-check steps, on the real Keychain with a made-up key and user
/// (`BiometricSelfCheck`): check-status, check-store, check-read, check-confirm,
/// check-delete, check-sweep.
struct BiometricGallery: View {
    let state: String
    @State private var settings = AppSettings()
    @State private var library = Library()
    @State private var showsInvite = false

    private static let userId = LowercaseUUID("e0000000-0000-4000-8000-0000000000aa")!

    static var requestedState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-BiometricGallery"), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    var body: some View {
        switch state {
        case "settings-off":
            settingsScreen(BiometricSettingState(kind: .faceID, isOn: false))
        case "settings-on":
            settingsScreen(BiometricSettingState(kind: .faceID, isOn: true))
        case "settings-working":
            settingsScreen(BiometricSettingState(kind: .faceID, isOn: false, isWorking: true))
        case "settings-no-passcode":
            settingsScreen(BiometricSettingState(kind: .faceID, isOn: false, note: BiometricCopy.noPasscode))
        case "settings-offline":
            settingsScreen(BiometricSettingState(kind: .faceID, isOn: false, note: BiometricCopy.offline(.faceID)))
        case "settings-not-confirmed":
            settingsScreen(BiometricSettingState(kind: .faceID, isOn: false, note: BiometricCopy.notConfirmed(.faceID)))
        case "unlock-offered":
            unlock(notice: nil, offer: .faceID)
        case "unlock-working":
            unlock(notice: nil, offer: .faceID, isWorking: true)
        case "unlock-starting":
            unlock(notice: nil, offer: .faceID, isWorking: true, starting: true)
        case "unlock-not-recognised":
            unlock(notice: BiometricCopy.notRecognised(.faceID), offer: .faceID)
        case "unlock-stale":
            unlock(notice: BiometricCopy.needsPassphrase(.faceID), offer: nil)
        case "unlock-changed":
            unlock(notice: BiometricCopy.changed(.faceID), offer: nil)
        case "unlock-locked-out":
            unlock(notice: BiometricCopy.lockedOut(.faceID), offer: nil)
        case "invite":
            // The question `SessionRootView` asks after a passphrase unlock, over the page.
            Theme.bgPrimary.ignoresSafeArea()
                .task { showsInvite = true }
                .alert(BiometricCopy.inviteTitle(.faceID), isPresented: $showsInvite) {
                    Button(BiometricCopy.inviteAccept(.faceID)) {}
                    Button(BiometricCopy.inviteDecline, role: .cancel) {}
                } message: {
                    Text(BiometricCopy.inviteMessage(.faceID))
                }
        case let step where step.hasPrefix("check-"):
            BiometricSelfCheckView(step: String(step.dropFirst("check-".count)))
        default:
            Text("Unknown gallery state: \(state)")
        }
    }

    private func unlock(notice: String?, offer: BiometricKind?, isWorking: Bool = false, starting: Bool = false) -> some View {
        UnlockScreen(notice: notice, lockoutSeconds: nil, isWorking: isWorking, hasRecoveryKey: true, onUnlock: { _ in }, biometricOffer: offer, biometricStarting: starting, onSignOut: {})
    }

    private func settingsScreen(_ state: BiometricSettingState) -> some View {
        SettingsScreen(settings: settings, library: library, userId: Self.userId) {}
            .environment(\.biometricSetting, BiometricSettingModel(state: state) { _ in })
            .appearance(settings)
    }
}

/// Runs one self-check step on appear and shows each line it produced, so a screenshot
/// is the record.
private struct BiometricSelfCheckView: View {
    let step: String
    @State private var lines: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Face ID self-check: \(step)")
                .font(SessionFonts.button)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(.footnote, design: .monospaced))
                    .accessibilityIdentifier("self-check-line")
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgPrimary)
        .foregroundStyle(Theme.textPrimary)
        .task { await run() }
    }

    private func run() async {
        lines.append("availability: \(BiometricSelfCheck.availability())")
        lines.append("biometric state readable: \(BiometricSelfCheck.hasBiometricState())")
        lines.append("before: \(BiometricSelfCheck.status())")
        switch step {
        case "store": lines.append(BiometricSelfCheck.store())
        case "read": lines.append(await BiometricSelfCheck.read())
        case "confirm": lines.append(await BiometricSelfCheck.confirm())
        case "delete": lines.append(BiometricSelfCheck.delete())
        case "sweep": lines.append(BiometricSelfCheck.sweepAsIfNewInstall())
        default: break
        }
        lines.append("after: \(BiometricSelfCheck.status())")
        // Also in a file in the app's own container, so a script can read the result
        // with `simctl get_app_container`. Debug builds only; it holds no key.
        let record = "\(step): \(lines.joined(separator: " | "))\n"
        if let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? Data(record.utf8).write(to: folder.appendingPathComponent("biometric-self-check.txt"))
        }
    }
}
#endif
