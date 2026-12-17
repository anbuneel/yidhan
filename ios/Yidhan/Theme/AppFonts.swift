import SwiftUI
import UIKit

/// Newsreader for the text the app draws but does not style view by view: the default
/// SwiftUI font, navigation titles, bar buttons, segmented choices and the search field
/// (`DESIGN.md`, iOS, Type). Before this, those fell back to SF, so most screens mixed
/// two typefaces. Surfaces the system owns (keyboard, menus, alerts, the share sheet)
/// stay SF: the app cannot style them.
///
/// Every face scales with Dynamic Type. The UIKit fonts are scaled once, at launch; a
/// text size changed while the app runs applies to them from the next launch.
enum AppFonts {
    static let regularName = "Newsreader16pt-Regular"
    static let semiboldName = "Newsreader16pt-SemiBold"

    /// The default for any `Text` with no font of its own.
    static let body = Font.custom(regularName, size: 19, relativeTo: .body)

    static func uiFont(_ name: String, size: CGFloat, style: UIFont.TextStyle) -> UIFont {
        // A missing face falls back to the system serif, never to nothing.
        let base = UIFont(name: name, size: size)
            ?? UIFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) }
            ?? .systemFont(ofSize: size)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }

    /// Sets the UIKit appearance the SwiftUI bars and controls draw with. Call once,
    /// before the first window.
    @MainActor static func applyToSystemControls() {
        let title = uiFont(semiboldName, size: 20, style: .headline)
        let largeTitle = uiFont(regularName, size: 34, style: .largeTitle)
        let barButton = uiFont(regularName, size: 19, style: .body)
        let segment = uiFont(regularName, size: 17, style: .subheadline)
        let segmentSelected = uiFont(semiboldName, size: 17, style: .subheadline)
        let field = uiFont(regularName, size: 19, style: .body)

        let bar = UINavigationBar.appearance()
        bar.titleTextAttributes = [.font: title]
        bar.largeTitleTextAttributes = [.font: largeTitle]
        for state: UIControl.State in [.normal, .highlighted, .disabled, .focused] {
            UIBarButtonItem.appearance().setTitleTextAttributes([.font: barButton], for: state)
        }
        UISegmentedControl.appearance().setTitleTextAttributes([.font: segment], for: .normal)
        UISegmentedControl.appearance().setTitleTextAttributes([.font: segmentSelected], for: .selected)
        UISearchTextField.appearance().font = field
    }
}
