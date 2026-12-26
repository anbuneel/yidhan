import SwiftUI
import YidhanCore
import YidhanSupabase

@main
struct YidhanApp: App {
    /// Built once, from the Info.plist values the build settings fill in. With none set,
    /// the session has no gateway and the app makes no network call.
    /// The sync's flush runs inside `beginBackgroundTask` (168-5).
    @State private var session = SessionFactory.makeSession(infoDictionary: YidhanApp.infoDictionary, background: UIKitBackgroundTasks())
    /// Theme, reading text size and auto-lock, from `UserDefaults`.
    @State private var settings = AppSettings()

    init() {
        AppFonts.applyToSystemControls()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                // The galleries open only on request, and never in a release build.
                if StoreFlowGallery.isRequested {
                    StoreFlowGallery()
                } else if RendererGallery.isRequested {
                    RendererGallery()
                } else if let state = SessionGallery.requestedState {
                    SessionGallery(state: state)
                } else if let state = LibraryGallery.requestedState {
                    LibraryGallery(state: state)
                } else if let state = SettingsGallery.requestedState {
                    SettingsGallery(state: state, settings: settings)
                } else if let state = BiometricGallery.requestedState {
                    BiometricGallery(state: state)
                } else if let state = ConflictGallery.requestedState {
                    ConflictGallery(state: state)
                } else if ProcessInfo.processInfo.arguments.contains("-SyncSelfCheck") {
                    SyncSelfCheckScreen()
                } else if ProcessInfo.processInfo.arguments.contains("-SetupSelfCheck") {
                    SetupSelfCheckScreen()
                } else if let state = SyncGallery.requestedState {
                    SyncGallery(state: state)
                } else if let state = LetterGallery.requestedState {
                    LetterGallery(state: state)
                } else {
                    SessionRootView(session: session, settings: settings)
                }
                #else
                SessionRootView(session: session, settings: settings)
                #endif
            }
            // The sans, with its own line, for any text without a font of its own
            // (`DESIGN.md`, iOS, Type). Serif text sets the serif and its line itself.
            .font(AppFonts.body)
            .appearance(settings)
            // Over everything, so the App Switcher snapshot never shows a note or a title.
            .privacyCover()
        }
        // iOS ran the app in the background after the auto-lock time.
        .backgroundTask(.appRefresh(BackgroundAutoLock.identifier)) { [session] in
            await session.wokeForAutoLock()
        }
    }

    private static var infoDictionary: [String: Any]? {
        #if DEBUG
        // A gallery run never builds a client.
        if StoreFlowGallery.isRequested || RendererGallery.isRequested || SessionGallery.requestedState != nil || LibraryGallery.requestedState != nil || SettingsGallery.requestedState != nil || BiometricGallery.requestedState != nil || ConflictGallery.requestedState != nil || SyncGallery.requestedState != nil || LetterGallery.requestedState != nil || ProcessInfo.processInfo.arguments.contains("-SyncSelfCheck") || ProcessInfo.processInfo.arguments.contains("-SetupSelfCheck") { return nil }
        #endif
        return Bundle.main.infoDictionary
    }
}
