import SwiftUI
import YidhanCore
import YidhanStore

/// Settings, opened from the library's menu: theme, reading text size, auto-lock, the
/// exports (`ExportViews.swift`: JSON, Markdown, full backup), the encrypted backup and
/// its restore (`BackupViews.swift`), and the app version. Lock now and Sign out stay in
/// the library's menu.
///
/// Every setting is stored by `AppSettings` and holds no secret and no note content.
/// Changing one never reloads or clears the library. Each export runs in memory
/// (`ExportController`, `AccountExportController`) and its files go to the share sheet as
/// data; locking removes this screen, which stops the export and dismisses the share
/// sheet.
struct SettingsScreen: View {
    /// What the screen does as it opens. Only the debug gallery asks for more than nothing.
    enum Start { case nothing, export, share, markdown, markdownShare, account, accountShare, backupPassphrase, backupShare }

    let settings: AppSettings
    /// The account whose auto-lock this sets. Nil: no auto-lock row.
    let userId: LowercaseUUID?
    let onDone: () -> Void
    let start: Start
    /// The deletion status, request and cancel (169-5). Nil: no Account section.
    let deletion: AccountDeletionModel?
    /// The restore (173-1). Nil: no Restore row. Only an account that can write has one.
    let restorer: BackupRestorer?

    @State private var exporter: ExportController
    @State private var markdownExporter: ExportController
    /// Nil without a server to read the account from.
    @State private var accountExporter: AccountExportController?
    /// The export whose files the share sheet shows.
    @State private var sharing: PlainExport?
    @State private var backup: BackupController
    @State private var isChoosingBackupPassphrase = false
    @State private var isSharingBackup = false
    @State private var isPickingBackup = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.recoveryKeySetting) private var recoveryKey

    init(settings: AppSettings, library: Library, userId: LowercaseUUID?, deletion: AccountDeletionModel? = nil, restorer: BackupRestorer? = nil, backup: BackupController? = nil, accountExport: (any AccountExportReader)? = nil, start: Start = .nothing, onDone: @escaping () -> Void) {
        self.settings = settings
        self.userId = userId
        self.start = start
        self.onDone = onDone
        self.deletion = deletion
        self.restorer = restorer
        _exporter = State(initialValue: ExportController(library: library))
        _markdownExporter = State(initialValue: ExportController(library: library, format: .markdown))
        _accountExporter = State(initialValue: userId.flatMap { userId in
            accountExport.map { AccountExportController(library: library, userId: userId, reader: $0) }
        })
        _backup = State(initialValue: backup ?? BackupController(library: library))
    }

    var body: some View {
        NavigationStack {
            List {
                appearance
                if let userId { autoLock(for: userId) }
                RecoveryKeySection()
                ExportSection(json: exporter, markdown: markdownExporter, account: accountExporter) { sharing = $0 }
                BackupSection(
                    backup: backup,
                    restorer: restorer,
                    onCreate: { isChoosingBackupPassphrase = true },
                    onShare: { isSharingBackup = true },
                    onRestore: { isPickingBackup = true }
                )
                if let deletion, deletion.isAvailable {
                    DeletionSection(deletion: deletion, now: Date())
                }
                about
            }
            // Plain rows with hairlines on the page, not the system's grouped white
            // boxes (`DESIGN.md`, iOS, Lists).
            .listStyle(.grouped)
            .listSectionSpacing(28)
            .scrollContentBackground(.hidden)
            .background(Theme.bgPrimary)
            .navigationTitle(SettingsCopy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.bgPrimary, for: .navigationBar)
            .sheet(isPresented: $isChoosingBackupPassphrase) {
                BackupPassphraseSheet(backup: backup) { isChoosingBackupPassphrase = false }
                    .appearance(settings)
            }
            .fileImporter(isPresented: $isPickingBackup, allowedContentTypes: [.data]) { result in
                restorer?.choose(pickerResult: result)
            }
            .toolbar {
                // Drawn here: a bar with its own background ignores the title font set in
                // `AppFonts`.
                ToolbarItem(placement: .principal) {
                    Text(SettingsCopy.title)
                        .font(LibraryFonts.barTitle)
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(SettingsCopy.done, action: onDone)
                        .font(SessionFonts.button)
                }
            }
        }
        .tint(Theme.accent)
        .background(
            ShareSheet(request: shareRequest) {
                // The sheet closed: let the files go. Sharing again builds them again.
                stopSharing()
            }
        )
        .background(
            ShareSheet(request: isSharingBackup ? .share(backup.files.map(SharedFile.backup)) : nil) {
                // The sheet closed: let the sealed files go.
                isSharingBackup = false
                backup.stop()
            }
        )
        .onChange(of: backup.files.isEmpty) { _, isEmpty in
            if isEmpty { isSharingBackup = false }
        }
        // The restore's steps, over settings, from a picked file to its result.
        .sheet(isPresented: Binding(
            get: { restorer.map { $0.state != .idle } ?? false },
            set: { shown in if !shown { restorer?.cancel() } }
        )) {
            if let restorer {
                RestoreSheet(restorer: restorer)
                    .appearance(settings)
            }
        }
        .task {
            switch start {
            case .nothing: return
            case .backupPassphrase:
                isChoosingBackupPassphrase = true
            case .backupShare:
                while backup.state == .preparing { try? await Task.sleep(for: .milliseconds(50)) }
                isSharingBackup = !backup.files.isEmpty
            case .export, .share:
                exporter.prepare()
                guard start == .share else { return }
                while exporter.state == .preparing { try? await Task.sleep(for: .milliseconds(50)) }
                if !exporter.files.isEmpty { sharing = .json }
            case .markdown, .markdownShare:
                markdownExporter.prepare()
                guard start == .markdownShare else { return }
                while markdownExporter.state == .preparing { try? await Task.sleep(for: .milliseconds(50)) }
                if !markdownExporter.files.isEmpty { sharing = .markdown }
            case .account, .accountShare:
                guard let accountExporter else { return }
                accountExporter.prepare()
                guard start == .accountShare else { return }
                while accountExporter.state == .preparing { try? await Task.sleep(for: .milliseconds(50)) }
                if !accountExporter.files.isEmpty { sharing = .account }
            }
        }
        // Stopped under the sheet (a lock): close it.
        .onChange(of: exporter.files.isEmpty) { _, isEmpty in
            if isEmpty, sharing == .json { sharing = nil }
        }
        .onChange(of: markdownExporter.files.isEmpty) { _, isEmpty in
            if isEmpty, sharing == .markdown { sharing = nil }
        }
        .onChange(of: accountExporter?.files.isEmpty ?? true) { _, isEmpty in
            if isEmpty, sharing == .account { sharing = nil }
        }
        .onDisappear {
            sharing = nil
            exporter.stop()
            markdownExporter.stop()
            accountExporter?.stop()
            isSharingBackup = false
            backup.stop()
            restorer?.cancel()
        }
        .recoveryKitSheet(recoveryKey?.kit, from: .settings, settings: settings)
        .task { await recoveryKey?.refresh() }
        .onDisappear { recoveryKey?.kit.clearSaved() }
        // "Letting go" and "Confirm it's you", over settings.
        .sheet(isPresented: Binding(
            get: { deletion?.step != nil },
            set: { shown in if !shown { deletion?.close() } }
        )) {
            if let deletion {
                LettingGoSheet(deletion: deletion)
                    .appearance(settings)
            }
        }
        .task {
            guard let deletion, start == .nothing else { return }
            await deletion.refresh()
        }
        // The App Switcher snapshot must not show this sheet either.
        .privacyCover()
    }

    /// The files of the export being shared, as the share sheet takes them.
    private var shareRequest: ShareRequest? {
        switch sharing {
        case .json?: .share(exporter.files.map(SharedFile.init))
        case .markdown?: .share(markdownExporter.files.map(SharedFile.markdown))
        case .account?: .share((accountExporter?.files ?? []).map(SharedFile.init))
        case nil: nil
        }
    }

    /// The sheet closed: the export it showed lets its files go.
    private func stopSharing() {
        switch sharing {
        case .json?: exporter.stop()
        case .markdown?: markdownExporter.stop()
        case .account?: accountExporter?.stop()
        case nil: break
        }
        sharing = nil
    }

    // MARK: Sections

    private var appearance: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                rowLabel(SettingsCopy.theme)
                WordChoice(
                    label: SettingsCopy.theme,
                    options: ThemeChoice.allCases,
                    selection: settings.theme ?? (colorScheme == .dark ? .dark : .light),
                    title: { $0.label },
                    choose: { settings.setTheme($0) }
                )
            }
            .padding(.vertical, 4)
            .listRowBackground(Theme.bgPrimary)

            VStack(alignment: .leading, spacing: 10) {
                rowLabel(SettingsCopy.textSize)
                WordChoice(
                    label: SettingsCopy.textSize,
                    options: TextSizeChoice.allCases,
                    selection: settings.textSize,
                    title: { $0.label },
                    choose: { settings.setTextSize($0) }
                )
                hint(SettingsCopy.textSizeHint)
            }
            .padding(.vertical, 4)
            .listRowBackground(Theme.bgPrimary)
        } header: {
            header(SettingsCopy.appearance)
        } footer: {
            hint(SettingsCopy.deviceHint)
        }
    }

    private func autoLock(for userId: LowercaseUUID) -> some View {
        Section {
            // A menu with the row drawn here, so the chosen time is Piazzolla too; a
            // `.menu` picker draws its value in SF.
            Menu {
                Picker(SettingsCopy.autoLock, selection: Binding(
                    get: { settings.autoLock(for: userId) },
                    set: { settings.setAutoLock($0, for: userId) }
                )) {
                    ForEach(AutoLockChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    rowLabel(SettingsCopy.autoLock)
                    Spacer(minLength: 8)
                    Text(settings.autoLock(for: userId).label)
                        .font(SessionFonts.field)
                        .foregroundStyle(Theme.accentText)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .foregroundStyle(Theme.accentText)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel(SettingsCopy.autoLock)
            .accessibilityValue(settings.autoLock(for: userId).label)
            .listRowBackground(Theme.bgPrimary)
            BiometricSettingRow()
        } header: {
            header(SettingsCopy.onThisDevice)
        } footer: {
            hint(SettingsCopy.autoLockHint)
        }
    }

    private var about: some View {
        Section {
            Link(destination: SettingsCopy.privacyPolicyURL) {
                Text(SettingsCopy.privacyPolicy)
                    .font(SessionFonts.field)
                    .foregroundStyle(Theme.accentText)
            }
            .listRowBackground(Theme.bgPrimary)
            LabeledContent {
                Text(SettingsCopy.versionText(
                    short: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                    build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                ))
                .font(SessionFonts.body)
                .foregroundStyle(Theme.textSecondary)
            } label: {
                rowLabel(SettingsCopy.version)
            }
            .listRowBackground(Theme.bgPrimary)
        } header: {
            header(SettingsCopy.about)
        }
    }

    // MARK: Pieces

    private func header(_ text: String) -> some View {
        Text(text)
            .font(LibraryFonts.chapter)
            .foregroundStyle(Theme.textSecondary)
            .textCase(nil)
    }

    private func rowLabel(_ text: String) -> some View {
        Text(text)
            .font(SessionFonts.field)
            .foregroundStyle(Theme.textPrimary)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .hintStyle()
    }
}

/// Owns whether the settings sheet is open, for the library it wraps. It lives inside the
/// `.unlocked` branch, so a lock, auto-lock or sign-out removes it with the sheet, and
/// the next unlock starts with settings closed.
struct SettingsSheetHost<Content: View>: View {
    let settings: AppSettings
    let library: Library
    let userId: LowercaseUUID?
    var deletion: AccountDeletionModel?
    var restorer: BackupRestorer?
    /// The full backup's server read (173-2). Nil: no full backup row.
    var accountExport: (any AccountExportReader)?
    @ViewBuilder let content: (_ openSettings: @escaping () -> Void) -> Content

    @State private var isOpen = false

    var body: some View {
        content { isOpen = true }
            .sheet(isPresented: $isOpen) {
                SettingsScreen(settings: settings, library: library, userId: userId, deletion: deletion, restorer: restorer, accountExport: accountExport) { isOpen = false }
                    .appearance(settings)
            }
    }
}
