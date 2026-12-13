import SpikeModel
import UIKit
import XCTest
@testable import TextKit2Spike

/// Puts a fresh SpikeEditor's text view in the app's key window, focused, so caret,
/// selection, layout and undo behave as they do on screen. Edits go through UIKeyInput
/// (`insertText`, `deleteBackward`), the path the keyboard uses, so the delegate runs.
@MainActor
final class Harness {
    let editor = SpikeEditor()
    var tv: SpikeTextView { editor.textView }

    init(_ html: String, height: CGFloat = 500) {
        let window = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first!
        tv.frame = CGRect(x: 0, y: 120, width: window.bounds.width, height: height)
        window.addSubview(tv)
        editor.load(html: html)
        XCTAssertTrue(tv.becomeFirstResponder(), "text view did not take focus")
        settle()
    }

    func tearDown() {
        XCTAssertNotNil(tv.textLayoutManager, "fell back to TextKit 1")
        tv.resignFirstResponder()
        tv.removeFromSuperview()
    }

    var html: String { editor.currentHTML }
    var bytes: [UInt8] { Array(html.utf8) }
    var caret: Int { tv.selectedRange.location }

    func setCaret(_ location: Int) {
        tv.selectedRange = NSRange(location: location, length: 0)
        settle()
    }

    func select(_ location: Int, _ length: Int) {
        tv.selectedRange = NSRange(location: location, length: length)
        settle()
    }

    /// The keyboard's path: ask the delegate, then insert. `insertText` alone skips the
    /// delegate (observed on iOS 27.2), so a test that only calls it tests nothing.
    func key(_ s: String) {
        let r = tv.selectedRange
        if tv.delegate?.textView?(tv, shouldChangeTextIn: r, replacementText: s) ?? true {
            tv.insertText(s)
        }
    }

    func type(_ text: String) {
        for ch in text { key(String(ch)) }
        settle()
    }

    func pressReturn() { key("\n"); settle() }
    func pressTab() { key("\t"); settle() }

    /// Backspace as the keyboard sends it: the delegate sees the selection, or the
    /// grapheme before the caret; at the very start only deleteBackward runs.
    func backspace() {
        let r = tv.selectedRange
        if r.length == 0 && r.location == 0 {
            tv.deleteBackward()
        } else {
            let range = r.length > 0 ? r : (tv.textStorage.string as NSString).rangeOfComposedCharacterSequence(at: r.location - 1)
            if tv.delegate?.textView?(tv, shouldChangeTextIn: range, replacementText: "") ?? true {
                tv.deleteBackward()
            }
        }
        settle()
    }
    func undo() { tv.undoManager?.undo(); settle() }
    func redo() { tv.undoManager?.redo(); settle() }

    /// Spin the run loop so layout runs and undo groups close, as between key presses.
    func settle() {
        tv.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    /// The text of each laid-out paragraph as TextKit 2 renders it, list markers included.
    /// Read from the layout fragments, so a stale marker on screen shows up here.
    func renderedParagraphs() -> [String] {
        guard let tlm = tv.textLayoutManager else { return [] }
        tlm.ensureLayout(for: tlm.documentRange)
        var out: [String] = []
        tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let p = fragment.textElement as? NSTextParagraph {
                out.append(p.attributedString.string)
            }
            return true
        }
        return out
    }

    /// Marker of each rendered list paragraph: the text before its content.
    func markers() -> [String] {
        renderedParagraphs().compactMap { para in
            guard para.hasPrefix("\t") else { return nil }
            let parts = para.split(separator: "\t", omittingEmptySubsequences: true)
            return parts.first.map(String.init)
        }
    }

    func caretRect(at location: Int) -> CGRect {
        let pos = tv.position(from: tv.beginningOfDocument, offset: location)!
        return tv.caretRect(for: pos)
    }

    /// Is the caret inside the visible part of the scroll view?
    func caretIsVisible() -> Bool {
        let rect = caretRect(at: caret)
        let visible = CGRect(origin: tv.contentOffset, size: tv.bounds.size)
        return visible.contains(CGPoint(x: rect.midX, y: rect.minY)) && visible.contains(CGPoint(x: rect.midX, y: rect.maxY - 1))
    }
}
