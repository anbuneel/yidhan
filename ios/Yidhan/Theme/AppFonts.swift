import SwiftUI
import UIKit

/// Piazzolla for the text the app draws but does not style view by view: the default
/// SwiftUI font, navigation titles, bar buttons, segmented choices and the search field
/// (`DESIGN.md`, iOS, Type). Before this, those fell back to SF, so most screens mixed
/// two typefaces. Surfaces the system owns (keyboard, menus, alerts, the share sheet)
/// stay SF: the app cannot style them.
///
/// Every face scales with Dynamic Type. The UIKit fonts are scaled once, at launch; a
/// text size changed while the app runs applies to them from the next launch.
enum AppFonts {
    // The PostScript names of the bundled faces, as the files in `ios/Yidhan/Fonts/`
    // carry them. This is the only place they are written: every other file asks here.
    // Piazzolla's are upstream's own ("PiazzollaRoman", "PiazzollaItalic"), kept as
    // `ios/scripts/build-fonts.py` writes them. A wrong name draws the system font and
    // says nothing, so `ios/scripts/check-fonts.swift` checks each against the built app.
    static let regularName = "PiazzollaRoman-Regular"
    static let italicName = "PiazzollaItalic-Italic"
    static let semiboldName = "PiazzollaRoman-SemiBold"
    static let semiboldItalicName = "PiazzollaItalic-SemiBoldItalic"
    static let monoRegularName = "CourierPrime-Regular"
    static let monoItalicName = "CourierPrime-Italic"
    static let monoBoldName = "CourierPrime-Bold"
    static let monoBoldItalicName = "CourierPrime-BoldItalic"

    /// Every face the app asks for by name.
    static let serifNames = [regularName, italicName, semiboldName, semiboldItalicName]
    static let monoNames = [monoRegularName, monoItalicName, monoBoldName, monoBoldItalicName]

    static func serifName(bold: Bool, italic: Bool) -> String {
        switch (bold, italic) {
        case (false, false): regularName
        case (false, true): italicName
        case (true, false): semiboldName
        case (true, true): semiboldItalicName
        }
    }

    static func monoName(bold: Bool, italic: Bool) -> String {
        switch (bold, italic) {
        case (false, false): monoRegularName
        case (false, true): monoItalicName
        case (true, false): monoBoldName
        case (true, true): monoBoldItalicName
        }
    }

    /// The note's title in the reader and the editor, in points at the default Dynamic
    /// Type setting. The reader multiplies it by the reading text size.
    static let noteTitleSize: CGFloat = 32

    // Sizes in points at the default Dynamic Type setting. Each is written once, here
    // or in `ReadingFonts`, `LibraryFonts`, `SessionFonts` and `WordChoiceFonts`.
    /// The default text, bar buttons and the search field.
    static let bodySize: CGFloat = 19
    /// A navigation bar's title, here and where a view draws its own (`LibraryFonts.barTitle`).
    static let barTitleSize: CGFloat = 20
    static let largeTitleSize: CGFloat = 34
    static let segmentSize: CGFloat = 17

    /// The default for any `Text` with no font of its own.
    static let body = Font.custom(regularName, size: bodySize, relativeTo: .body)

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
        let title = uiFont(semiboldName, size: barTitleSize, style: .headline)
        let largeTitle = uiFont(regularName, size: largeTitleSize, style: .largeTitle)
        let barButton = uiFont(regularName, size: bodySize, style: .body)
        let segment = uiFont(regularName, size: segmentSize, style: .subheadline)
        let segmentSelected = uiFont(semiboldName, size: segmentSize, style: .subheadline)
        let field = uiFont(regularName, size: bodySize, style: .body)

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
