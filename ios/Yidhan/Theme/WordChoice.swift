import SwiftUI

/// A choice drawn as words: the options in a row, the chosen one in the accent text colour
/// with a 1 pt underline. The tag filter's look, used for every small set of options in
/// place of segmented controls and filled chips (`DESIGN.md`, iOS, Choices are words).
struct WordChoice<Value: Hashable>: View {
    let label: String
    let options: [Value]
    let selection: Value
    var isEnabled = true
    /// Optional per-option accessibility identifier, for UI tests.
    var identifier: ((Value) -> String)? = nil
    let title: (Value) -> String
    let choose: (Value) -> Void

    var body: some View {
        // One row, or one word per line when the text is too large for a row. A word is
        // never broken.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) { words }
            VStack(alignment: .leading, spacing: 4) { words }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var words: some View {
        ForEach(options, id: \.self) { option in
            let selected = option == selection
            Button { choose(option) } label: {
                Text(title(option))
                    .font(selected ? WordChoiceFonts.selected : WordChoiceFonts.regular)
                    .foregroundStyle(color(selected: selected))
                    .overlay(alignment: .bottom) {
                        if selected {
                            Rectangle()
                                .fill(Theme.accentText)
                                .frame(height: 1)
                                .offset(y: 4)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(identifier?(option) ?? "")
        }
    }

    private func color(selected: Bool) -> Color {
        if !isEnabled { return Theme.textTertiary }
        return selected ? Theme.accentText : Theme.textSecondary
    }
}

enum WordChoiceFonts {
    static let size: CGFloat = 16
    static let regular = Font.custom(AppFonts.regularName, size: size, relativeTo: .callout)
    static let selected = Font.custom(AppFonts.semiboldName, size: size, relativeTo: .callout)
}
