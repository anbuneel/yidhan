import SwiftUI
import YidhanCore
import YidhanStore

/// Settings, opened from the library's menu: theme, reading text size, auto-lock, the
/// export, the encrypted backup and its restore (`BackupViews.swift`), and the app version. Lock now and Sign out stay in the library's menu.
///
/// Every setting is stored by `AppSettings` and holds no secret and no note content.
/// Changing one never reloads or clears the library. The export runs in memory
/// (`ExportController`) and its files go to the share sheet as data; locking removes
/// this screen, which stops the export and dismisses the share sheet.
struct SettingsScreen: View {
    /// What the screen does as it opens. Only the debug gallery asks for more than nothing.
    enum Start { case nothing, export, share, backupPassphrase, backupShare }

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
    @State private var isSharing = false
    @State private var backup: BackupController
    @State private var isChoosingBackupPassphrase = false
    @State private var isSharingBackup = false
    @State private var isPickingBackup = false
    @Environment(\.colorScheme) private var colorScheme

    init(settings: AppSettings, library: Library, userId: LowercaseUUID?, deletion: AccountDeletionModel? = nil, restorer: BackupRestorer? = nil, backup: BackupController? = nil, start: Start = .nothing, onDone: @escaping () -> Void) {
        self.settings = settings
        self.userId = userId
        self.start = start
        self.onDone = onDone
        self.deletion = deletion
        self.restorer = restorer
        _exporter = State(initialValue: ExportController(library: library))
        _backup = State(initialValue: backup ?? BackupController(library: library))
    }

    var body: some View {
        NavigationStack {
            List {
                appearance
                if let userId { autoLock(for: userId) }
                export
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
            ShareSheet(request: isSharing ? .share(exporter.files.map(SharedFile.init)) : nil) {
                // The sheet closed: let the files go. Sharing again builds them again.
                isSharing = false
                exporter.stop()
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
            case .backupPassphrase:
                isChoosingBackupPassphrase = true
                return
            case .backupShare:
                while backup.state == .preparing { try? await Task.sleep(for: .milliseconds(50)) }
                isSharingBackup = !backup.files.isEmpty
                return
            default: break
            }
            guard start != .nothing else { return }
            exporter.prepare()
            guard start == .share else { return }
            while exporter.state == .preparing { try? await Task.sleep(for: .milliseconds(50)) }
            isSharing = !exporter.files.isEmpty
        }
        .onChange(of: exporter.files.isEmpty) { _, isEmpty in
            // Stopped under the sheet (a lock): close it.
            if isEmpty { isSharing = false }
        }
        .onDisappear {
            isSharing = false
            exporter.stop()
            isSharingBackup = false
            backup.stop()
            restorer?.cancel()
        }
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
            // A menu with the row drawn here, so the chosen time is Newsreader too; a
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

    private var export: some View {
        Section {
            switch exporter.state {
            case .idle:
                Button {
                    exporter.prepare()
                } label: {
                    Label(ExportCopy.action, systemImage: "square.and.arrow.up")
                        .font(SessionFonts.field)
                        .foregroundStyle(Theme.accentText)
                }
                .listRowBackground(Theme.bgPrimary)
            case .preparing:
                HStack(spacing: 12) {
                    ProgressView()
                    Text(ExportCopy.preparing)
                        .font(SessionFonts.body)
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button(ExportCopy.cancel) { exporter.stop() }
                        .font(SessionFonts.quietButton)
                }
                .listRowBackground(Theme.bgPrimary)
            case .ready(let result):
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(ExportCopy.lines(result).enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(index == 0 ? SessionFonts.field : SessionFonts.notice)
                            .foregroundStyle(index == 0 ? Theme.textPrimary : Theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(Theme.bgPrimary)
                if !result.isEmpty {
                    Button {
                        isSharing = true
                    } label: {
                        Label(ExportCopy.share, systemImage: "square.and.arrow.up")
                            .font(SessionFonts.button)
                            .foregroundStyle(Theme.accentText)
                    }
                    .listRowBackground(Theme.bgPrimary)
                }
                Button(ExportCopy.cancel) { exporter.stop() }
                    .font(SessionFonts.field)
                    .foregroundStyle(Theme.textSecondary)
                    .listRowBackground(Theme.bgPrimary)
            }
        } header: {
            header(SettingsCopy.yourNotes)
        } footer: {
            if exporter.state == .idle { hint(ExportCopy.notEncrypted) }
        }
    }

    private var about: some View {
        Section {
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
    @ViewBuilder let content: (_ openSettings: @escaping () -> Void) -> Content

    @State private var isOpen = false

    var body: some View {
        content { isOpen = true }
            .sheet(isPresented: $isOpen) {
                SettingsScreen(settings: settings, library: library, userId: userId, deletion: deletion, restorer: restorer) { isOpen = false }
                    .appearance(settings)
            }
    }
}
