import UIKit
import YidhanCore

/// Draws a note on pages, as a PDF in memory. Share as PDF and Print both use it, so what
/// prints is what is shared. Nothing is written to disk.
///
/// The layout follows the web's print styles (`src/index.css`, `@media print`): the title
/// at 24pt, the body at 12pt, 18mm margins, black on white whatever the app's theme, code
/// wrapped and highlights underlined. Only the title and the note are on the page. A page
/// break never falls between a heading and the text it heads.
enum NotePDF {
    static let a4 = CGSize(width: 595.28, height: 841.89)
    static let letter = CGSize(width: 612, height: 792)

    /// US Letter where it is the normal paper, A4 everywhere else.
    static func paper(for region: Locale.Region?) -> CGSize {
        let letterRegions: Set<String> = ["US", "CA", "MX", "PH", "CL", "CO", "VE", "CR", "GT", "SV", "NI", "PA", "PR", "DO"]
        return letterRegions.contains(region?.identifier ?? "") ? letter : a4
    }

    @MainActor static func data(title: String, document: NoteDocument, paper: CGSize = paper(for: Locale.current.region)) -> Data {
        var layout = PageLayout(paper: paper)
        layout.lay(title: title, blocks: PrintedBlock.blocks(of: document))

        let format = UIGraphicsPDFRendererFormat()
        // The title only: no author, device or app name goes into the file.
        format.documentInfo = [kCGPDFContextTitle as String: title.isEmpty ? NoteTitleRule.placeholder : title]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: paper), format: format)
        return renderer.pdfData { context in
            for (index, page) in layout.pages.enumerated() {
                context.beginPage()
                for draw in page { draw(context) }
                if layout.pages.count > 1 {
                    let number = NSAttributedString(string: "\(index + 1)", attributes: [.font: PrintFont.serif(9), .foregroundColor: PrintColor.quiet])
                    let size = number.size()
                    number.draw(at: CGPoint(x: (paper.width - size.width) / 2, y: paper.height - PageLayout.margin / 2 - size.height / 2))
                }
            }
        }
    }
}

/// Fixed colours: paper is white in both themes.
private enum PrintColor {
    static let text = UIColor(white: 0.07, alpha: 1)
    static let quiet = UIColor(white: 0.4, alpha: 1)
    static let line = UIColor(white: 0.7, alpha: 1)
    static let codeFill = UIColor(white: 0.955, alpha: 1)
}

/// Fixed sizes: the paper does not follow Dynamic Type or the reading text size.
private enum PrintFont {
    static func serif(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> UIFont {
        let name = switch (bold, italic) {
        case (false, false): "Newsreader16pt-Regular"
        case (false, true): "Newsreader16pt-Italic"
        case (true, false): "Newsreader16pt-SemiBold"
        case (true, true): "Newsreader16pt-SemiBoldItalic"
        }
        return named(name, size, design: .serif)
    }

    static func mono(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> UIFont {
        let name = switch (bold, italic) {
        case (false, false): "CourierPrime-Regular"
        case (false, true): "CourierPrime-Italic"
        case (true, false): "CourierPrime-Bold"
        case (true, true): "CourierPrime-BoldItalic"
        }
        return named(name, size, design: .monospaced)
    }

    private static func named(_ name: String, _ size: CGFloat, design: UIFontDescriptor.SystemDesign) -> UIFont {
        if let font = UIFont(name: name, size: size) { return font }
        let system = UIFont.systemFont(ofSize: size)
        return system.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? system
    }
}

@MainActor
private struct PageLayout {
    typealias Draw = (UIGraphicsPDFRendererContext) -> Void

    /// 18mm, the web's `@page` margin.
    static let margin: CGFloat = 51
    static let body: CGFloat = 12
    private static let listIndent: CGFloat = 20
    private static let quoteIndent: CGFloat = 18
    private static let codePadding: CGFloat = 8

    let paper: CGSize
    private(set) var pages: [[Draw]] = [[]]
    private var y: CGFloat = margin

    init(paper: CGSize) { self.paper = paper }

    private var top: CGFloat { Self.margin }
    private var bottom: CGFloat { paper.height - Self.margin }
    private var atTop: Bool { y <= top }

    mutating func lay(title: String, blocks: [PrintedBlock]) {
        var laid: [LaidBlock] = []
        if !title.isEmpty {
            let text = NSAttributedString(string: title, attributes: [
                .font: PrintFont.serif(24), .foregroundColor: PrintColor.text, .paragraphStyle: Self.paragraph(spacing: 2),
            ])
            laid.append(LaidBlock(text: text, width: paper.width - 2 * Self.margin, x: Self.margin, gapAfter: 18, leads: true))
        }
        for (index, block) in blocks.enumerated() {
            laid.append(lay(block, previous: index > 0 ? blocks[index - 1] : nil))
        }
        for index in laid.indices {
            let gap = index == 0 || atTop ? 0 : max(laid[index].gapBefore, laid[index - 1].gapAfter)
            // A heading moves to the next page when the first line after it would not fit.
            if laid[index].leads, !atTop, y + gap + needed(from: index, in: laid) > bottom { newPage() }
            place(laid[index], after: index > 0 ? laid[index - 1] : nil, gap: atTop ? 0 : gap)
        }
    }

    /// The height a heading must have free: itself, any headings straight after it, and
    /// the first line of what they head.
    private func needed(from start: Int, in laid: [LaidBlock]) -> CGFloat {
        var height: CGFloat = 0
        var index = start
        while index < laid.count {
            if index > start { height += max(laid[index].gapBefore, laid[index - 1].gapAfter) }
            guard laid[index].leads else { return height + (laid[index].lines.first?.rect.height ?? 0) }
            height += laid[index].height
            index += 1
        }
        return height
    }

    private mutating func newPage() {
        pages.append([])
        y = top
    }

    private mutating func draw(_ operation: @escaping Draw) {
        pages[pages.count - 1].append(operation)
    }

    // MARK: One block

    private func lay(_ block: PrintedBlock, previous: PrintedBlock?) -> LaidBlock {
        // Deep nesting stops indenting, so a block is never squeezed to nothing.
        let lists = CGFloat(min(block.listDepth, 8)) * Self.listIndent
        let quotes = CGFloat(min(block.quoteDepth, 4)) * Self.quoteIndent
        let isCode = block.kind == .code
        let inset = isCode ? Self.codePadding : 0
        let x = Self.margin + lists + quotes + inset
        let width = paper.width - Self.margin - x - inset
        let sameList = block.listDepth > 0 && (previous?.listDepth ?? 0) > 0

        let laid = LaidBlock(text: Self.attributed(block), width: width, x: x)
        laid.marker = block.marker
        laid.markerFont = Self.font(block, style: InlineStyle())
        laid.isRule = block.kind == .rule
        laid.isCode = isCode
        laid.quoteBars = (0..<min(block.quoteDepth, 4)).map { Self.margin + lists + CGFloat($0) * Self.quoteIndent }
        switch block.kind {
        case .heading(let level):
            laid.leads = true
            laid.gapBefore = level == 1 ? 20 : level == 2 ? 17 : 14
            laid.gapAfter = 5
        case .paragraph:
            laid.gapBefore = sameList ? 3 : 10
            laid.gapAfter = block.listDepth > 0 ? 3 : 10
        case .code:
            laid.gapBefore = 14
            laid.gapAfter = 14
        case .rule:
            laid.gapBefore = 12
            laid.gapAfter = 12
        }
        return laid
    }

    private mutating func place(_ block: LaidBlock, after previous: LaidBlock?, gap: CGFloat) {
        // Quote bars and the code fill join across the gap between two blocks that share
        // them, on one page.
        let joins = previous.map { !$0.quoteBars.isEmpty && !block.quoteBars.isEmpty } ?? false
        var barStart = joins && !atTop ? y : nil
        y += gap

        if block.isRule {
            if y + 1 > bottom { newPage() }
            let rect = CGRect(x: paper.width / 2 - 30, y: y, width: 60, height: 0.5)
            draw { _ in
                PrintColor.line.setFill()
                UIRectFill(rect)
            }
            y += 1
            return
        }

        for (index, line) in block.lines.enumerated() {
            if y + line.rect.height > bottom, !atTop {
                newPage()
                barStart = nil
            }
            let lineTop = y
            let height = line.rect.height
            if block.isCode {
                let isFirst = index == 0, isLast = index == block.lines.count - 1
                let pad = Self.codePadding
                let fill = CGRect(
                    x: block.x - pad, y: lineTop - (isFirst ? pad * 0.75 : 0),
                    width: block.width + 2 * pad, height: height + (isFirst ? pad * 0.75 : 0) + (isLast ? pad * 0.75 : 0)
                )
                draw { _ in
                    PrintColor.codeFill.setFill()
                    UIRectFill(fill)
                }
            }
            for bar in block.quoteBars {
                let start = barStart ?? lineTop
                let rect = CGRect(x: bar, y: start, width: 1.5, height: lineTop + height - start)
                draw { _ in
                    PrintColor.line.setFill()
                    UIRectFill(rect)
                }
            }
            barStart = nil
            if index == 0, let marker = block.marker { draw(marker, of: block, line: line, lineTop: lineTop) }

            let origin = CGPoint(x: block.x, y: lineTop - line.rect.minY)
            let manager = block.manager, glyphs = line.glyphs
            draw { _ in
                // Holds the block, and so its text storage, until the page is drawn.
                withExtendedLifetime(block) {
                    manager.drawBackground(forGlyphRange: glyphs, at: origin)
                    manager.drawGlyphs(forGlyphRange: glyphs, at: origin)
                }
            }
            for (url, rect) in block.links(in: line) {
                let target = rect.offsetBy(dx: origin.x, dy: origin.y)
                draw { $0.setURL(url, for: target) }
            }
            y += height
        }
    }

    private mutating func draw(_ marker: PrintedBlock.Marker, of block: LaidBlock, line: LaidBlock.Line, lineTop: CGFloat) {
        let baseline = lineTop + line.baseline
        let right = block.x - 6
        let label: String
        switch marker {
        case .bullet: label = "\u{2022}"
        case .number(let number): label = "\(number)."
        case .checkbox(let isChecked):
            let box = CGRect(x: right - 9, y: baseline - 8.5, width: 9, height: 9)
            draw { _ in
                PrintColor.text.setStroke()
                let outline = UIBezierPath(roundedRect: box, cornerRadius: 1.5)
                outline.lineWidth = 0.8
                outline.stroke()
                guard isChecked else { return }
                let tick = UIBezierPath()
                tick.move(to: CGPoint(x: box.minX + 2, y: box.midY + 0.3))
                tick.addLine(to: CGPoint(x: box.minX + 3.9, y: box.maxY - 2.2))
                tick.addLine(to: CGPoint(x: box.maxX - 1.9, y: box.minY + 2.3))
                tick.lineWidth = 1.1
                tick.stroke()
            }
            return
        }
        let font = block.markerFont
        let text = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: PrintColor.text])
        let point = CGPoint(x: right - text.size().width, y: baseline - font.ascender)
        draw { _ in text.draw(at: point) }
    }

    // MARK: Text

    private static func paragraph(spacing: CGFloat, align: TextAlign? = nil) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = spacing
        style.alignment = switch align {
        case .left?: .left
        case .center?: .center
        case .right?: .right
        case .justify?: .justified
        case nil: .natural
        }
        return style
    }

    private static func size(_ block: PrintedBlock) -> CGFloat {
        switch block.kind {
        case .heading(1): 20
        case .heading(2): 16.5
        case .heading: 13.5
        case .code: 10
        case .paragraph, .rule: body
        }
    }

    private static func font(_ block: PrintedBlock, style: InlineStyle) -> UIFont {
        let size = size(block)
        let isHeading = if case .heading = block.kind { true } else { false }
        let bold = isHeading || style.isBold
        if block.kind == .code { return PrintFont.mono(size) }
        let italic = style.isItalic || block.quoteDepth > 0
        return style.isCode ? PrintFont.mono(size * 0.9, bold: bold, italic: italic) : PrintFont.serif(size, bold: bold, italic: italic)
    }

    private static func attributed(_ block: PrintedBlock) -> NSAttributedString {
        let spacing: CGFloat = switch block.kind {
        case .heading: 2
        case .code: 3
        case .paragraph, .rule: 4.5
        }
        let paragraph = paragraph(spacing: spacing, align: block.align)
        let result = NSMutableAttributedString()
        for run in block.runs {
            let style = run.isHardBreak ? InlineStyle() : run.style
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font(block, style: style), .foregroundColor: PrintColor.text, .paragraphStyle: paragraph,
            ]
            if block.isStruck || style.isStruck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            // A highlight is underlined, as the web prints it: a pale fill is lost on paper.
            if style.isUnderlined || style.link != nil || style.background == .highlight {
                attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
            if style.background == .code { attributes[.backgroundColor] = PrintColor.codeFill }
            // Not `.link`: the layout manager would draw it in the system's blue.
            if let url = style.link { attributes[.printedLink] = url }
            // A hard break is a new line of the same paragraph, not a new paragraph.
            let text = run.isHardBreak ? "\u{2028}" : run.text
            result.append(NSAttributedString(string: text, attributes: attributes))
        }
        if result.length == 0 {
            // An empty paragraph is a blank line, as on screen.
            result.append(NSAttributedString(string: " ", attributes: [.font: font(block, style: InlineStyle()), .paragraphStyle: paragraph]))
        }
        return result
    }
}

extension NSAttributedString.Key {
    /// A link that passed `LinkPolicy`, for the PDF's clickable areas.
    fileprivate static let printedLink = NSAttributedString.Key("yidhan.printedLink")
}

/// A block's text broken into lines at its width. Each line can go on its own page.
@MainActor
private final class LaidBlock {
    struct Line {
        let rect: CGRect
        let glyphs: NSRange
        /// From the top of the line to the baseline.
        let baseline: CGFloat
    }

    let x: CGFloat
    let width: CGFloat
    let manager = NSLayoutManager()
    private let storage: NSTextStorage
    private let container: NSTextContainer
    private(set) var lines: [Line] = []

    var gapBefore: CGFloat = 0
    var gapAfter: CGFloat
    /// Must stay on the page of what follows it.
    var leads: Bool
    var marker: PrintedBlock.Marker?
    var markerFont = PrintFont.serif(12)
    var isRule = false
    var isCode = false
    var quoteBars: [CGFloat] = []

    var height: CGFloat { lines.reduce(0) { $0 + $1.rect.height } }

    init(text: NSAttributedString, width: CGFloat, x: CGFloat, gapAfter: CGFloat = 0, leads: Bool = false) {
        self.x = x
        self.width = width
        self.gapAfter = gapAfter
        self.leads = leads
        storage = NSTextStorage(attributedString: text)
        container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var found: [Line] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { [manager] rect, _, _, glyphs, _ in
            found.append(Line(rect: rect, glyphs: glyphs, baseline: manager.location(forGlyphAt: glyphs.location).y))
        }
        lines = found
    }

    func links(in line: Line) -> [(URL, CGRect)] {
        var result: [(URL, CGRect)] = []
        let characters = manager.characterRange(forGlyphRange: line.glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.printedLink, in: characters) { value, range, _ in
            guard let url = value as? URL else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            result.append((url, manager.boundingRect(forGlyphRange: NSIntersectionRange(glyphs, line.glyphs), in: container)))
        }
        return result
    }
}
