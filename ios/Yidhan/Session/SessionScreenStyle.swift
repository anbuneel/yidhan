import SwiftUI

/// Shared look for the sign-in and vault screens: the page colour with no panel, serif
/// type, one CTA button per screen. Every colour is a theme token.
///
/// Fonts: Newsreader, the faces `ReadingFonts` bundles, scaled with Dynamic Type. The bundle has
/// regular and semibold; semibold stands in for the web's 500 on controls.
enum SessionFonts {
    private static let regular = "Newsreader16pt-Regular"
    private static let semibold = "Newsreader16pt-SemiBold"

    static let title = Font.custom(regular, size: 32, relativeTo: .title)
    static let body = Font.custom(regular, size: 18, relativeTo: .subheadline)
    static let label = Font.custom(regular, size: 16, relativeTo: .footnote)
    /// 16 pt or more, so an input never sits below the iOS minimum.
    static let field = Font.custom(regular, size: 19, relativeTo: .body)
    static let button = Font.custom(semibold, size: 19, relativeTo: .body)
    static let quietButton = Font.custom(semibold, size: 16, relativeTo: .footnote)
    static let notice = Font.custom(regular, size: 16, relativeTo: .footnote)
}

/// A full screen: the content straight on the page colour, 24 pt from the edges. No
/// panel around it: the web's centred card suits a wide window, and on a phone it read
/// as a box in a box (`DESIGN.md`, iOS, Screens not panels). The width stays capped, so
/// a wide screen keeps a readable column.
struct SessionSheet<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Theme.bgPrimary.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .frame(maxWidth: 440, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 56)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }
}

struct SessionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(SessionFonts.title)
            .foregroundStyle(Theme.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SessionBody: View {
    let text: String

    var body: some View {
        Text(text)
            .font(SessionFonts.body)
            .foregroundStyle(Theme.textSecondary)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A labelled input: the label above, the field on the page colour with the input border.
struct SessionField<Field: View>: View {
    let label: String
    @ViewBuilder var field: Field

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(SessionFonts.label)
                .foregroundStyle(Theme.textSecondary)
            field
                .font(SessionFonts.field)
                .foregroundStyle(Theme.textPrimary)
                .tint(Theme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(Theme.bgPrimary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.inputBorder))
                .accessibilityLabel(label)
        }
    }
}

/// The one filled button on a screen (the CTA tokens; the dark theme flips them).
struct SessionPrimaryButton: View {
    let title: String
    var isBusy = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView().tint(Theme.ctaText)
                }
                Text(title)
            }
            .font(SessionFonts.button)
            // Off reads as off, not as a faded CTA: the tinted surface and tertiary text,
            // which stay readable (`DESIGN.md`, iOS, Buttons). Busy keeps the CTA colours.
            .foregroundStyle(isEnabled || isBusy ? Theme.ctaText : Theme.textTertiary)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(isEnabled || isBusy ? Theme.ctaBg : Theme.bgTertiary, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled || isBusy)
    }
}

/// A plain text action under the main one, such as Sign out.
struct SessionQuietButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(SessionFonts.quietButton)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// A hint under a field or a setting: the notice size in `textSecondary`, with room
    /// between its lines. Newsreader's own line height is tight at this size.
    func hintStyle() -> some View {
        font(SessionFonts.notice)
            .foregroundStyle(Theme.textSecondary)
            .lineSpacing(3)
    }
}

/// An error under a form, read out when it appears.
struct SessionNotice: View {
    let text: String

    var body: some View {
        Text(text)
            .font(SessionFonts.notice)
            .foregroundStyle(Theme.destructive)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.updatesFrequently)
    }
}
