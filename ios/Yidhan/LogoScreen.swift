import SwiftUI

/// The first screen: the leaf mark on the theme page colour, in light and dark.
struct LogoScreen: View {
    var body: some View {
        ZStack {
            Theme.bgPrimary.ignoresSafeArea()
            LogoMark()
                .frame(width: 120, height: 120)
        }
    }
}

/// The full leaf drawing from src/components/logoPaths.ts (FULL_MARK). The sun is
/// marigold; the leaf takes the accent, as --color-brand-leaf does on the web.
/// Both images are single-colour templates with the same view box, so they overlay.
struct LogoMark: View {
    var body: some View {
        ZStack {
            Image("LogoSun")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(Theme.brandMarigold)
            Image("LogoLeaf")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(Theme.accent)
        }
        .scaledToFit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Yidhan")
        .accessibilityAddTraits(.isImage)
    }
}

#Preview("Light") {
    LogoScreen().preferredColorScheme(.light)
}

#Preview("Dark") {
    LogoScreen().preferredColorScheme(.dark)
}
