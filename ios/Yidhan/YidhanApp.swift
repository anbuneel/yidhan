import SwiftUI
import YidhanCore

@main
struct YidhanApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            // The renderer gallery opens only on request, and never in a release build.
            if RendererGallery.isRequested {
                RendererGallery()
            } else {
                LogoScreen()
            }
            #else
            LogoScreen()
            #endif
        }
    }
}
