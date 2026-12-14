import SwiftUI
import YidhanCore

extension EnvironmentValues {
    /// The reading text size (`TextSizeChoice.scale`): 0.9, 1 or 1.15. The note renderer
    /// multiplies its font sizes by it, and Dynamic Type scales the result, as the web's
    /// `--reading-scale` multiplies its rem sizes.
    @Entry var readingScale: CGFloat = 1
}

extension ThemeChoice {
    var colorScheme: ColorScheme {
        switch self {
        case .light: .light
        case .dark: .dark
        }
    }
}

/// Applies the theme and the reading text size to everything under it.
///
/// The theme sets the window's appearance, so every colour from `Theme.generated.swift`
/// (each one a light and dark pair) switches with it, sheets and the share sheet
/// included. No theme chosen: the device's appearance applies. Neither setting touches
/// the session or the library.
struct AppearanceModifier: ViewModifier {
    let settings: AppSettings

    func body(content: Content) -> some View {
        content
            .preferredColorScheme(settings.theme?.colorScheme)
            .environment(\.readingScale, CGFloat(settings.textSize.scale))
    }
}

extension View {
    func appearance(_ settings: AppSettings) -> some View {
        modifier(AppearanceModifier(settings: settings))
    }
}
