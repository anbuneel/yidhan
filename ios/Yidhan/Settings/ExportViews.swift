import SwiftUI
import UniformTypeIdentifiers
import YidhanCore

// The plain exports in settings, under "Your notes": the JSON export (172-4), the
// Markdown export and the full backup (173-2). One runs at a time. Each is built in memory
// and goes to the share sheet as data; nothing is written by the app. A lock removes
// settings, which stops the export and closes the sheet.

extension UTType {
    /// A `.md` file.
    static let markdownFile = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
}

extension SharedFile {
    static func markdown(_ file: ExportFile) -> SharedFile {
        SharedFile(name: file.name, data: file.data, type: .markdownFile)
    }
}

/// Which plain export is on screen.
enum PlainExport: Equatable {
    case json, markdown, account
}

/// "Your notes": the three export rows, or the one export that is running or ready.
struct ExportSection: View {
    let json: ExportController
    let markdown: ExportController
    /// Nil: no full backup row (no server to read the account from).
    let account: AccountExportController?
    let onShare: (PlainExport) -> Void

    /// The export on screen: the first that is not idle.
    var active: PlainExport? {
        if json.state != .idle { return .json }
        if markdown.state != .idle { return .markdown }
        if let account, account.state != .idle { return .account }
        return nil
    }

    var body: some View {
        Section {
            switch active {
            case nil:
                row(ExportCopy.action, systemImage: "square.and.arrow.up") { start(.json) }
                row(ExportCopy.markdownAction, systemImage: "doc.plaintext") { start(.markdown) }
                if account != nil {
                    row(AccountExportCopy.action, systemImage: "person.crop.square") { start(.account) }
                }
            case .json?:
                plainRows(json, kind: .json)
            case .markdown?:
                plainRows(markdown, kind: .markdown)
            case .account?:
                if let account { accountRows(account) }
            }
        } header: {
            Text(SettingsCopy.yourNotes)
                .font(LibraryFonts.chapter)
                .foregroundStyle(Theme.textSecondary)
                .textCase(nil)
        } footer: {
            if active == nil {
                Text(account == nil ? ExportCopy.notEncrypted : "\(ExportCopy.notEncrypted) \(AccountExportCopy.hint)")
                    .hintStyle()
            }
        }
    }

    /// Starts one export and stops the others.
    private func start(_ kind: PlainExport) {
        if kind != .json { json.stop() }
        if kind != .markdown { markdown.stop() }
        if kind != .account { account?.stop() }
        switch kind {
        case .json: json.prepare()
        case .markdown: markdown.prepare()
        case .account: account?.prepare()
        }
    }

    @ViewBuilder private func plainRows(_ exporter: ExportController, kind: PlainExport) -> some View {
        switch exporter.state {
        case .idle:
            EmptyView()
        case .preparing:
            preparing(ExportCopy.preparing) { exporter.stop() }
        case .ready(let result):
            summary(ExportCopy.lines(result, format: exporter.format))
            if !result.isEmpty { shareRow { onShare(kind) } }
            cancelRow { exporter.stop() }
        case .failed(let message):
            failed(message, retry: { start(kind) }, cancel: { exporter.stop() })
        }
    }

    @ViewBuilder private func accountRows(_ exporter: AccountExportController) -> some View {
        switch exporter.state {
        case .idle:
            EmptyView()
        case .preparing:
            preparing(AccountExportCopy.preparing) { exporter.stop() }
        case .ready(let result, let letters):
            summary(AccountExportCopy.lines(result, letters: letters))
            if !result.isEmpty { shareRow { onShare(.account) } }
            cancelRow { exporter.stop() }
        case .failed(let failure):
            failed(AccountExportCopy.failure(failure), retry: { start(.account) }, cancel: { exporter.stop() })
        }
    }

    // MARK: Pieces

    private func row(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(SessionFonts.field)
                .foregroundStyle(Theme.accentText)
        }
        .listRowBackground(Theme.bgPrimary)
    }

    private func preparing(_ text: String, cancel: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
                .font(SessionFonts.body)
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Button(ExportCopy.cancel, action: cancel)
                .font(SessionFonts.quietButton)
        }
        .listRowBackground(Theme.bgPrimary)
    }

    private func summary(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(index == 0 ? SessionFonts.field : SessionFonts.notice)
                    .foregroundStyle(index == 0 ? Theme.textPrimary : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(Theme.bgPrimary)
    }

    private func shareRow(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(ExportCopy.share, systemImage: "square.and.arrow.up")
                .font(SessionFonts.button)
                .foregroundStyle(Theme.accentText)
        }
        .listRowBackground(Theme.bgPrimary)
    }

    private func cancelRow(_ action: @escaping () -> Void) -> some View {
        Button(ExportCopy.cancel, action: action)
            .font(SessionFonts.field)
            .foregroundStyle(Theme.textSecondary)
            .listRowBackground(Theme.bgPrimary)
    }

    @ViewBuilder private func failed(_ message: String, retry: @escaping () -> Void, cancel: @escaping () -> Void) -> some View {
        SessionNotice(text: message)
            .padding(.vertical, 4)
            .listRowBackground(Theme.bgPrimary)
        row(AccountExportCopy.tryAgain, systemImage: "arrow.clockwise", action: retry)
        cancelRow(cancel)
    }
}
