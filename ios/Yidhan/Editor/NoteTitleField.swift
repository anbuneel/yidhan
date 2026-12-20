import SwiftUI
import UIKit
import YidhanCore

/// The note's title: plain text above the body, as on the web (167-5).
///
/// - Single line, as the web's title: typed Return moves to the start of the body and
///   inserts nothing. A pasted newline is kept, as the web's textarea keeps it.
/// - Never parsed as HTML. `<b>` stays the four characters typed.
/// - No Smart typography: the web runs it only in the body. iOS's own smart quotes and
///   dashes are off too, so the title is stored as typed. Autocorrect and spell check
///   stay on.
/// - The reader's title face and size, scaled with Dynamic Type.
final class NoteTitleTextView: UITextView, UITextViewDelegate {
    var onChange: ((String) -> Void)?
    var onReturn: (() -> Void)?

    let placeholder: UILabel = {
        let label = UILabel()
        label.text = NoteTitleRule.placeholder
        label.isAccessibilityElement = false
        label.adjustsFontForContentSizeCategory = true
        return label
    }()

    init() {
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = UIEdgeInsets(top: 20, left: 20, bottom: 4, right: 20)
        textContainer.lineFragmentPadding = 0
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        allowsEditingTextAttributes = false
        returnKeyType = .next
        adjustsFontForContentSizeCategory = true
        font = Self.titleFont
        textColor = EditorStyle.textPrimary
        tintColor = EditorStyle.uiColor(Theme.accent)
        accessibilityIdentifier = "note-title"
        accessibilityLabel = "Title"
        placeholder.font = Self.titleFont
        placeholder.textColor = EditorStyle.uiColor(Theme.textPlaceholder)
        addSubview(placeholder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The reader's title: `AppFonts.noteTitleSize`, relative to Title 1 (`LibraryFonts.readerTitle`).
    static var titleFont: UIFont {
        let base = UIFont(name: AppFonts.regularName, size: AppFonts.noteTitleSize) ?? .systemFont(ofSize: AppFonts.noteTitleSize)
        return UIFontMetrics(forTextStyle: .title1).scaledFont(for: base)
    }

    override var text: String! {
        didSet { placeholder.isHidden = !(text ?? "").isEmpty }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.frame = CGRect(
            x: textContainerInset.left,
            y: textContainerInset.top,
            width: bounds.width - textContainerInset.left - textContainerInset.right,
            height: placeholder.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        )
    }

    /// Paste is plain text: the title holds no formatting. The text, newlines included,
    /// goes in as pasted.
    override func paste(_ sender: Any?) {
        guard isEditable, let string = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString else { return }
        insertText(string)
    }

    override func pasteAndMatchStyle(_ sender: Any?) { paste(sender) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) || action == #selector(toggleUnderline(_:)) {
            return false
        }
        if action == #selector(paste(_:)) || action == #selector(pasteAndMatchStyle(_:)) {
            return isEditable && (UIPasteboard.general.hasStrings || UIPasteboard.general.hasURLs)
        }
        return super.canPerformAction(action, withSender: sender)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // A typed Return, not one inside composing text, moves to the body (the web's
        // `handleTitleKeyDown`). A paste of several lines is not a typed Return.
        if text == "\n", markedTextRange == nil {
            onReturn?()
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !self.text.isEmpty
        invalidateIntrinsicContentSize()
        // Composing text is not the title yet.
        guard markedTextRange == nil else { return }
        onChange?(self.text)
    }

    override var intrinsicContentSize: CGSize {
        let width = bounds.width > 0 ? bounds.width : UIScreen.main.bounds.width
        return CGSize(width: UIView.noIntrinsicMetric, height: sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}

struct NoteTitleField: UIViewRepresentable {
    let textView: NoteTitleTextView

    func makeUIView(context: Context) -> NoteTitleTextView {
        textView.setContentCompressionResistancePriority(.required, for: .vertical)
        textView.setContentHuggingPriority(.required, for: .vertical)
        return textView
    }

    func updateUIView(_ view: NoteTitleTextView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NoteTitleTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width
        return CGSize(width: width, height: uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}
