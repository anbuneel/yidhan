import CoreText
import SwiftUI
import UIKit

/// Two families, by what the words are (`DESIGN.md`, iOS, Type). Piazzolla, the serif,
/// sets the writer's words and headings: note title and text, card and row titles and
/// excerpts, the reader, section and screen headings, navigation titles, and the PDF.
/// Commissioner, the sans, sets what you press or scan: buttons, tags, dates, counts,
/// save and sync words, the search field, forms, settings rows, hints, banners, errors
/// and toolbar labels. The sans is the default, so a view that names no font is sans.
/// Surfaces the system owns (keyboard, menus, alerts, the share sheet) stay SF: the app
/// cannot style them.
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
    static let sansRegularName = "Commissioner-Regular"
    static let sansSemiboldName = "Commissioner-SemiBold"
    static let monoRegularName = "CourierPrime-Regular"
    static let monoItalicName = "CourierPrime-Italic"
    static let monoBoldName = "CourierPrime-Bold"
    static let monoBoldItalicName = "CourierPrime-BoldItalic"

    /// Every face the app asks for by name.
    static let serifNames = [regularName, italicName, semiboldName, semiboldItalicName]
    static let sansNames = [sansRegularName, sansSemiboldName]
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
    // or in `ReadingFonts`, `LibraryFonts`, `SessionFonts` and `WordChoiceFonts`. They
    // are iOS's own sizes: Piazzolla's lowercase is tall enough at them, so the 2pt
    // added for Newsreader came back off on 2026-12-20 (`DECISIONS.md`, 2026-12-16).
    /// The default text, bar buttons and the search field, all sans.
    static let bodySize: CGFloat = 17
    /// A navigation bar's title, here and where a view draws its own (`LibraryFonts.barTitle`).
    static let barTitleSize: CGFloat = 18
    static let largeTitleSize: CGFloat = 32
    static let segmentSize: CGFloat = 15

    /// The serif's line height, in ems. Piazzolla's own is 1.42 em (ascent 1.11,
    /// descent 0.31, no gap), against Newsreader's 1.00; left alone, the library held
    /// four notes where it held five. 19/17 gives each line the height Newsreader gave
    /// it 2pt larger: note text at 17 sits on Newsreader 19's 19pt line.
    static let serifLineHeight: CGFloat = 19.0 / 17.0

    /// `serifLineHeight` as a multiple of the face's own line, which is what SwiftUI's
    /// `_lineHeightMultiple` and UIKit's `lineHeightMultiple` take. Both take the cut
    /// from above the text: the baseline stays one descent above the line's bottom,
    /// and the reader and the editor put it in the same place. Read from the bundled
    /// face, so a rebuilt file keeps the line; 1 if the face is missing.
    static let serifLineMultiple: CGFloat = {
        guard let font = UIFont(name: regularName, size: 100), font.lineHeight > 0 else { return 1 }
        return serifLineHeight * 100 / font.lineHeight
    }()

    /// UIKit's caret beside Piazzolla is taller than the serif's line and reaches into
    /// the line above (20.7pt on a 19pt line, iOS 27.2 simulator). This keeps its
    /// bottom, where the editor reads the baseline from, and cuts it to the line.
    /// Courier Prime and the system fonts keep theirs.
    @MainActor static func caretRect(_ rect: CGRect, in textView: UITextView, at position: UITextPosition) -> CGRect {
        guard let font = textView.fontBesideCaret(at: position), font.fontName.hasPrefix("Piazzolla") else { return rect }
        let line = font.lineHeight * serifLineMultiple
        guard rect.height > line + 0.5 else { return rect }
        var cut = rect
        cut.origin.y = rect.maxY - line
        cut.size.height = line
        return cut
    }

    /// A list's bullet, as a share of the text's size. Newsreader drew "•" as a disc
    /// 0.248 em across, centred 0.218 em above the baseline: 4.7pt at 19pt. Piazzolla's
    /// is 0.176 em, 3pt at 17pt, too small for the accent colour to show. The bullet
    /// is drawn larger and lower so it is Newsreader's disc at 19pt, scaled to the text.
    static let bulletDiameter: CGFloat = 0.248 * 19 / 17
    static let bulletCentre: CGFloat = 0.218 * 19 / 17

    /// How to draw the bullet of `face` to `bulletDiameter`: its size as a multiple of
    /// the text's, and how far below the baseline its own baseline goes, as a share of
    /// the text's size. Read from the face's glyph. (1, 0) for a face with no bullet.
    static func bulletFit(face: String) -> (scale: CGFloat, drop: CGFloat) {
        let font = CTFontCreateWithName(face as CFString, 100, nil)
        var character: UniChar = 0x2022
        var glyph: CGGlyph = 0
        guard (CTFontCopyPostScriptName(font) as String) == face,
              CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
        else { return (1, 0) }
        var bounds = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .default, &glyph, &bounds, 1)
        guard bounds.width > 0 else { return (1, 0) }
        let scale = bulletDiameter * 100 / bounds.width
        let drop = (bounds.midY * scale / 100) - bulletCentre
        return (scale, drop)
    }

    /// The paragraph style the serif's lines need in UIKit; `style` is added to.
    static func serifParagraph(_ style: NSMutableParagraphStyle = NSMutableParagraphStyle()) -> NSMutableParagraphStyle {
        style.lineHeightMultiple = serifLineMultiple
        return style
    }

    /// The default for any `Text` with no font of its own: the sans.
    static let body = AppFont.sans(size: bodySize, relativeTo: .body)

    static func uiFont(_ name: String, size: CGFloat, style: UIFont.TextStyle) -> UIFont {
        // A missing face falls back to the system font of its kind, never to nothing.
        let design: UIFontDescriptor.SystemDesign = sansNames.contains(name) ? .default : .serif
        let base = UIFont(name: name, size: size)
            ?? UIFont.systemFont(ofSize: size).fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) }
            ?? .systemFont(ofSize: size)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }

    /// Sets the UIKit appearance the SwiftUI bars and controls draw with. Call once,
    /// before the first window.
    @MainActor static func applyToSystemControls() {
        // A bar's title is a heading: serif. What you press or type in is sans.
        let title = uiFont(semiboldName, size: barTitleSize, style: .headline)
        let largeTitle = uiFont(regularName, size: largeTitleSize, style: .largeTitle)
        let barButton = uiFont(sansRegularName, size: bodySize, style: .body)
        let segment = uiFont(sansRegularName, size: segmentSize, style: .subheadline)
        let segmentSelected = uiFont(sansSemiboldName, size: segmentSize, style: .subheadline)
        let field = uiFont(sansRegularName, size: bodySize, style: .body)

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

/// A font and its family. The family decides the line: Piazzolla's own line is 1.42 em
/// and is set to `AppFonts.serifLineHeight`; Commissioner's is 1.22 em, close to SF's,
/// and is kept. Set through `View.font(_: AppFont)`, which sets both, so no view can take
/// the font without its line. Every face scales with Dynamic Type through `relativeTo`.
struct AppFont {
    enum Family { case serif, sans }

    let family: Family
    /// The face's PostScript name, and its size at the default Dynamic Type setting.
    let name: String
    let size: CGFloat
    let font: Font

    private init(family: Family, name: String, size: CGFloat, relativeTo style: Font.TextStyle) {
        self.family = family
        self.name = name
        self.size = size
        font = .custom(name, size: size, relativeTo: style)
    }

    static func serif(size: CGFloat, relativeTo style: Font.TextStyle, semibold: Bool = false, italic: Bool = false) -> AppFont {
        AppFont(family: .serif, name: AppFonts.serifName(bold: semibold, italic: italic), size: size, relativeTo: style)
    }

    /// The sans has no italic: nothing in the interface is set in one, dates included.
    static func sans(size: CGFloat, relativeTo style: Font.TextStyle, semibold: Bool = false) -> AppFont {
        AppFont(family: .sans, name: semibold ? AppFonts.sansSemiboldName : AppFonts.sansRegularName, size: size, relativeTo: style)
    }

    /// The `_lineHeightMultiple` this family's text takes.
    var lineMultiple: CGFloat { family == .serif ? AppFonts.serifLineMultiple : 1 }
}

extension View {
    /// Sets `appFont` and its family's line height on everything inside.
    func font(_ appFont: AppFont) -> some View {
        font(appFont.font).environment(\._lineHeightMultiple, appFont.lineMultiple)
    }

    /// The serif's line height (`AppFonts.serifLineHeight`) for every `Text` inside,
    /// for a view that sets Piazzolla through a plain `Font`: the reader's blocks.
    func serifLines() -> some View {
        environment(\._lineHeightMultiple, AppFonts.serifLineMultiple)
    }

    /// The font's own line height, for text that is not the serif inside a view that
    /// sets the serif's line: Courier Prime and the system fonts.
    func naturalLines() -> some View {
        environment(\._lineHeightMultiple, 1)
    }
}

extension UITextView {
    /// The font of the text the caret at `position` stands in: the character after it,
    /// or before it at the end of the text.
    func fontBesideCaret(at position: UITextPosition) -> UIFont? {
        let length = textStorage.length
        guard length > 0 else { return (typingAttributes[.font] as? UIFont) ?? font }
        let offset = self.offset(from: beginningOfDocument, to: position)
        return textStorage.attribute(.font, at: min(max(offset, 0), length - 1), effectiveRange: nil) as? UIFont
    }
}
