import SwiftUI
import YidhanCore
import YidhanStore

/// The library's sync line for the test account (`SyncIndicator.tsx` on the web). It
/// shows nothing when all is well and never says "synced". Each state has its own icon
/// and words, so none relies on colour alone. The words come from `SyncStatusLine`; the
/// raw error never reaches this view.
struct SyncStatusLineView: View {
    let model: SyncStatusModel

    var body: some View {
        let line = model.line
        if let text = line.text {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: Self.icon(line))
                    .foregroundStyle(Self.iconColor(line))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: text)
                        .font(LibraryFonts.preview)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(line.accessibilityLabel ?? text)
                    if let title = line.retryTitle {
                        Button(title) { Task { await model.retry() } }
                            .font(LibraryFonts.preview)
                            .foregroundStyle(Theme.accentText)
                            .disabled(!line.offersRetry)
                            .opacity(line.offersRetry ? 1 : 0.6)
                            .accessibilityIdentifier("sync-retry-blocked")
                    } else if let caption = line.caption {
                        Text(verbatim: caption)
                            .font(LibraryFonts.tag)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgTertiary)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("sync-status-line")
        }
    }

    private static func icon(_ line: SyncStatusLine) -> String {
        switch line {
        case .blocked: return "exclamationmark.triangle"
        case .offline: return "icloud.slash"
        case .pending, .hidden: return "clock"
        }
    }

    private static func iconColor(_ line: SyncStatusLine) -> Color {
        if case .blocked = line { return Theme.destructive }
        return Theme.textSecondary
    }
}
