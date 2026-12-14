import SwiftUI
import YidhanCore
import YidhanSupabase

@main
struct YidhanApp: App {
    /// Built once, from the Info.plist values the build settings fill in. With none set,
    /// the session has no gateway and the app makes no network call.
    @State private var session = SessionFactory.makeSession(infoDictionary: YidhanApp.infoDictionary)
    /// Theme, reading text size and auto-lock, from `UserDefaults`.
    @State private var settings = AppSettings()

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
                } else {
                    SessionRootView(session: session, settings: settings)
                }
                #else
                SessionRootView(session: session, settings: settings)
                #endif
            }
            .appearance(settings)
            // Over everything, so the App Switcher snapshot never shows a note or a title.
            .privacyCover()
        }
    }

    private static var infoDictionary: [String: Any]? {
        #if DEBUG
        // A gallery run never builds a client.
        if StoreFlowGallery.isRequested || RendererGallery.isRequested || SessionGallery.requestedState != nil || LibraryGallery.requestedState != nil || SettingsGallery.requestedState != nil || BiometricGallery.requestedState != nil || ConflictGallery.requestedState != nil { return nil }
        #endif
        return Bundle.main.infoDictionary
    }
}
