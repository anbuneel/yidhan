import SwiftUI
import YidhanCore

/// Google and GitHub, side by side, in the web's order (`OAuthButton` in
/// `src/components/Auth.tsx`). At the largest text sizes they stack.
struct OAuthButtonRow: View {
    /// The provider whose sheet is running, if any.
    let working: OAuthProvider?
    let isEnabled: Bool
    let action: (OAuthProvider) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttons }
            VStack(spacing: 12) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(OAuthProvider.allCases, id: \.self) { provider in
            OAuthButton(provider: provider, isWorking: working == provider, isEnabled: isEnabled) {
                action(provider)
            }
        }
    }
}

/// The web's secondary auth button: the sheet colour, a hairline border, the provider's
/// mark and name. While its sheet runs it reads "Redirecting...", as on the web.
struct OAuthButton: View {
    let provider: OAuthProvider
    let isWorking: Bool
    let isEnabled: Bool
    let action: () -> Void

    @ScaledMetric(relativeTo: .body) private var markSize: CGFloat = 20

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isWorking {
                    Text(OAuthCopy.redirecting)
                } else {
                    mark
                        .frame(width: markSize, height: markSize)
                        .opacity(isEnabled ? 1 : 0.4)
                        .accessibilityHidden(true)
                    Text(provider.label)
                }
            }
            .font(SessionFonts.button)
            // Text is never faded: off is the tertiary colour; the logo mark dims instead.
            .foregroundStyle(isEnabled ? Theme.textPrimary : Theme.textTertiary)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Theme.bgSecondary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.glassBorder))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(isWorking ? OAuthCopy.redirecting : OAuthCopy.accessibilityLabel(provider))
    }

    @ViewBuilder private var mark: some View {
        switch provider {
        case .google:
            // Google's own colours, as the web draws it.
            Image("GoogleMark").resizable().scaledToFit()
        case .github:
            Image("GitHubMark").resizable().renderingMode(.template).scaledToFit().foregroundStyle(Theme.textPrimary)
        }
    }
}

/// The hairline with "or continue with email" between the providers and the form.
struct OrContinueWithEmail: View {
    var body: some View {
        HStack(spacing: 16) {
            line
            Text(OAuthCopy.divider)
                .font(SessionFonts.label)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .layoutPriority(1)
            line
        }
    }

    private var line: some View {
        Rectangle().fill(Theme.glassBorder).frame(height: 1)
    }
}
