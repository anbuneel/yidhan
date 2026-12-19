import SwiftUI
import UniformTypeIdentifiers
import YidhanCore
import YidhanStore

// 173-1: the encrypted backup and its restore, in settings under the export.
//
// The backup is built in memory (`BackupController`) and goes to the share sheet as data:
// no file is written, and only sealed bytes are ever held. The restore reads the picked
// file into memory, opens it with its own passphrase, shows what it holds, and writes
// only on Restore (`BackupRestorer`). A passphrase typed here lives in the field until it
// is handed on, then the field is cleared; it is never stored or logged.

extension UTType {
    /// A `.yidhan` file. Not declared by the app: the share sheet only needs the name.
    static let yidhanBackup = UTType(filenameExtension: "yidhan", conformingTo: .data) ?? .data
}

extension SharedFile {
    static func backup(_ file: ExportFile) -> SharedFile {
        SharedFile(name: file.name, data: file.data, type: .yidhanBackup)
    }
}

/// "Encrypted backup": make one, and, for an account that can write, restore one.
struct BackupSection: View {
    let backup: BackupController
    /// Nil: no Restore row (an account that cannot write, or a database behind).
    let restorer: BackupRestorer?
    let onCreate: () -> Void
    let onShare: () -> Void
    let onRestore: () -> Void

    var body: some View {
        Section {
            switch backup.state {
            case .idle:
                row(BackupCopy.createAction, systemImage: "lock.doc", action: onCreate)
            case .preparing:
                HStack(spacing: 12) {
                    ProgressView()
                    Text(BackupCopy.creating)
                        .font(SessionFonts.body)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button(BackupCopy.cancel) { backup.stop() }
                        .font(SessionFonts.quietButton)
                }
                .listRowBackground(Theme.bgPrimary)
            case .ready(let result):
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(BackupCopy.lines(result).enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(index == 0 ? SessionFonts.field : SessionFonts.notice)
                            .foregroundStyle(index == 0 ? Theme.textPrimary : Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(Theme.bgPrimary)
                if !result.isEmpty {
                    Button(action: onShare) {
                        Label(BackupCopy.share, systemImage: "square.and.arrow.up")
                            .font(SessionFonts.button)
                            .foregroundStyle(Theme.accentText)
                    }
                    .listRowBackground(Theme.bgPrimary)
                }
                Button(BackupCopy.cancel) { backup.stop() }
                    .font(SessionFonts.field)
                    .foregroundStyle(Theme.textSecondary)
                    .listRowBackground(Theme.bgPrimary)
            case .failed(let message):
                SessionNotice(text: message)
                    .padding(.vertical, 4)
                    .listRowBackground(Theme.bgPrimary)
                row(BackupCopy.createAction, systemImage: "lock.doc", action: onCreate)
            }
            if restorer != nil {
                row(BackupCopy.restoreAction, systemImage: "arrow.down.doc", action: onRestore)
            }
        } header: {
            Text(BackupCopy.sectionTitle)
                .font(LibraryFonts.chapter)
                .foregroundStyle(Theme.textSecondary)
                .textCase(nil)
        } footer: {
            if backup.state == .idle {
                Text(restorer == nil ? BackupCopy.hint : BackupCopy.hintWithRestore)
                    .hintStyle()
            }
        }
    }

    private func row(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(SessionFonts.field)
                .foregroundStyle(Theme.accentText)
        }
        .listRowBackground(Theme.bgPrimary)
    }
}

/// "Choose a backup passphrase": entered twice, checked against the web's policy, then
/// handed to the backup. The fields are cleared on submit, on leaving and when the app
/// goes to the background.
struct BackupPassphraseSheet: View {
    let backup: BackupController
    let onClose: () -> Void

    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var error: String?
    @FocusState private var focus: Field?
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @Environment(\.galleryBackupPassphrase) private var galleryPassphrase
    #endif

    enum Field { case passphrase, confirmation }

    var body: some View {
        SessionSheet {
            SessionTitle(text: BackupCopy.createTitle)
                .padding(.bottom, 12)
            SessionBody(text: BackupCopy.createBody)
                .padding(.bottom, 20)
            SessionField(label: BackupCopy.passphraseLabel) {
                SecureField(BackupCopy.passphraseLabel, text: $passphrase)
                    .textContentType(.newPassword)
                    .submitLabel(.next)
                    .focused($focus, equals: .passphrase)
                    .onSubmit { focus = .confirmation }
            }
            .padding(.bottom, 12)
            SessionField(label: BackupCopy.confirmLabel) {
                SecureField(BackupCopy.confirmLabel, text: $confirmation)
                    .textContentType(.newPassword)
                    .submitLabel(.go)
                    .focused($focus, equals: .confirmation)
                    .onSubmit(create)
            }
            .padding(.bottom, 12)
        }
        // Pinned above the keyboard: with both fields up, the explanation pushes the
        // button under the keyboard, and the refusal with it. The strength line sits in
        // the bar too, where the refusal replaces it, so neither is cut by the bar.
        .pinnedActions {
            if let error {
                SessionNotice(text: error)
                    .padding(.bottom, 12)
            } else {
                Text(BackupCopy.strengthHint(passphrase))
                    .hintStyle()
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 12)
            }
            SessionPrimaryButton(title: BackupCopy.create, action: create)
                .padding(.bottom, 8)
            SessionQuietButton(title: BackupCopy.cancel) {
                clear()
                onClose()
            }
        }
        .onAppear {
            focus = .passphrase
            #if DEBUG
            if let (first, second) = galleryPassphrase {
                passphrase = first
                confirmation = second
                create()
            }
            #endif
        }
        .onDisappear(perform: clear)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { clear() }
        }
        .privacyCover()
    }

    private func create() {
        let typed = (passphrase, confirmation)
        if let problem = backup.start(passphrase: typed.0, confirmation: typed.1) {
            error = problem
            confirmation = ""
            return
        }
        clear()
        onClose()
    }

    private func clear() {
        passphrase = ""
        confirmation = ""
        error = nil
    }
}

/// The restore, after a file is picked: its passphrase, what it holds, then the result.
/// Shown while the restorer is not idle; closing it cancels the restore.
struct RestoreSheet: View {
    let restorer: BackupRestorer

    @State private var passphrase = ""
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        SessionSheet {
            switch restorer.state {
            case .idle:
                EmptyView()
            case .needsPassphrase(let fileName, let error):
                passphraseStep(fileName: fileName, error: error, isWorking: false)
            case .opening(let fileName):
                passphraseStep(fileName: fileName, error: nil, isWorking: true)
            case .review(let summary):
                review(summary, isWorking: false)
            case .restoring(let summary):
                review(summary, isWorking: true)
            case .done(let result):
                SessionTitle(text: RestoreCopy.title)
                    .padding(.bottom, 12)
                Text(RestoreCopy.restored(result.notes))
                    .font(SessionFonts.field)
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.bottom, 8)
                if restorer.session.isOffline {
                    SessionBody(text: RestoreCopy.syncsLater)
                        .padding(.bottom, 8)
                }
                SessionPrimaryButton(title: RestoreCopy.done) { restorer.cancel() }
                    .padding(.top, 12)
            case .failed(let message):
                SessionTitle(text: RestoreCopy.title)
                    .padding(.bottom, 12)
                SessionNotice(text: message)
                    .padding(.bottom, 20)
                SessionPrimaryButton(title: RestoreCopy.done) { restorer.cancel() }
            }
        }
        .pinnedActions {
            switch restorer.state {
            case .needsPassphrase(_, let error):
                passphraseActions(error: error, isWorking: false)
            case .opening:
                passphraseActions(error: nil, isWorking: true)
            default:
                EmptyView()
            }
        }
        .onDisappear { passphrase = "" }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { passphrase = "" }
        }
        .interactiveDismissDisabled(restorer.isWorking)
        .privacyCover()
    }

    @ViewBuilder
    private func passphraseStep(fileName: String, error: String?, isWorking: Bool) -> some View {
        SessionTitle(text: RestoreCopy.openTitle)
            .padding(.bottom, 8)
        Text(fileName)
            .font(SessionFonts.notice)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(2)
            .truncationMode(.middle)
            .padding(.bottom, 12)
        SessionBody(text: RestoreCopy.openBody)
            .padding(.bottom, 20)
        SessionField(label: RestoreCopy.passphraseLabel) {
            SecureField(RestoreCopy.passphraseLabel, text: $passphrase)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focused)
                .disabled(isWorking)
                .onSubmit(open)
        }
        .padding(.bottom, 12)
        .onAppear { focused = true }
    }

    @ViewBuilder
    private func passphraseActions(error: String?, isWorking: Bool) -> some View {
        if let error {
            SessionNotice(text: error)
                .padding(.bottom, 12)
        }
        SessionPrimaryButton(title: isWorking ? RestoreCopy.opening : RestoreCopy.open, isBusy: isWorking, action: open)
            .padding(.bottom, 8)
        SessionQuietButton(title: RestoreCopy.cancel) { cancel() }
    }

    @ViewBuilder
    private func review(_ summary: BackupRestorer.Summary, isWorking: Bool) -> some View {
        SessionTitle(text: RestoreCopy.title)
            .padding(.bottom, 8)
        Text(summary.fileName)
            .font(SessionFonts.notice)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(2)
            .truncationMode(.middle)
            .padding(.bottom, 12)
        Text(RestoreCopy.contents(summary))
            .font(SessionFonts.field)
            .foregroundStyle(Theme.textPrimary)
            .padding(.bottom, 8)
        if let made = summary.createdAt {
            SessionBody(text: RestoreCopy.made(made))
                .padding(.bottom, 8)
        }
        if let newTags = RestoreCopy.newTags(summary.newTagCount) {
            SessionBody(text: newTags)
                .padding(.bottom, 8)
        }
        SessionBody(text: RestoreCopy.addedNotReplaced)
            .padding(.bottom, 20)
        SessionPrimaryButton(title: isWorking ? RestoreCopy.restoring : RestoreCopy.restore, isBusy: isWorking) {
            restorer.confirm()
        }
        .padding(.bottom, 8)
        if !isWorking {
            SessionQuietButton(title: RestoreCopy.cancel) { cancel() }
        }
    }

    private func open() {
        guard !restorer.isWorking else { return }
        let typed = passphrase
        passphrase = ""
        focused = false
        restorer.open(passphrase: typed)
    }

    private func cancel() {
        passphrase = ""
        restorer.cancel()
    }
}

extension View {
    /// The sheet's error and buttons, held at the bottom of the sheet and above the
    /// keyboard, so they show without a scroll. The content scrolls above them.
    func pinnedActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                actions()
            }
            .frame(maxWidth: 440, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background(Theme.bgPrimary)
        }
    }
}

extension BackupRestorer {
    /// Reads a file the Files picker returned and hands it over. The read is mapped, so a
    /// large file is not copied into memory before the size check refuses it.
    func choose(pickerResult result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            chooseFailed()
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            chooseFailed()
            return
        }
        // Copied out of the mapping, so nothing reads the file once access ends.
        choose(fileName: url.lastPathComponent, data: data.count > BackupRestore.maxFileByteCount ? data : Data(data))
    }
}
