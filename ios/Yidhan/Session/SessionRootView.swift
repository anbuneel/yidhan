import SwiftUI
import YidhanCore
import YidhanStore

/// Shows the screen `AppSession` is on, and tells it when the app goes to the background
/// and comes back, for auto-lock. The privacy cover is applied above this, in `YidhanApp`.
struct SessionRootView: View {
    let session: AppSession
    let settings: AppSettings

    @Environment(\.scenePhase) private var scenePhase
    /// The open notes of the test account's sync session (168-5). Nil for every other
    /// account.
    @State private var synced = SyncedNotesHolder()

    var body: some View {
        content
            .task {
                // The auto-lock time is read from settings at each move to the background.
                session.autoLockSetting = { [settings] in settings.autoLock(for: $0).duration }
                // The key goes when that time is up, if iOS wakes the app then.
                session.autoLockWake = BackgroundAutoLock()
                // Face ID unlock. On the first launch after an install this deletes any
                // key an earlier install left in the Keychain.
                session.attachBiometric(.system())
                // Words still on an open note screen reach the store before sign-out counts
                // what this phone would lose.
                session.saveOpenNotes = { [synced] in synced.current?.flushAll(.background) }
                await session.start()
            }
            // The reader's own Sign out, when this phone holds work the server does not.
            // Cancel is the default and changes nothing.
            .signOutConfirmation(
                session.signOutConfirmation,
                onConfirm: { Task { await session.confirmSignOut() } },
                onCancel: { session.cancelSignOut() }
            )
            .onChange(of: scenePhase) { _, phase in
                // The open note is saved before the sync's background push starts.
                if phase == .background { synced.current?.flushAll(.background) }
                session.sceneDidChange(to: AppPhase(phase))
            }
            // The app registers `com.yidhan.app` for the OAuth callback, so iOS may open it
            // with such a URL from anywhere. The session ignores every one: the callback
            // counts only when the browser sheet that asked for it returns it.
            .onOpenURL { session.handleOpenURL($0) }
            // 169-5: after each sign-in, the account's deletion status. A pending request
            // shows "Welcome back" over everything, as on the web.
            .task(id: session.user?.id) {
                guard session.user != nil else { return }
                await session.deletion.checkAfterSignIn()
            }
            .fullScreenCover(isPresented: Binding(
                get: { session.deletion.welcomeBack != nil && session.user != nil },
                set: { _ in }
            )) {
                if let request = session.deletion.welcomeBack {
                    WelcomeBackScreen(
                        request: request,
                        now: Date(),
                        error: session.deletion.error,
                        isWorking: session.deletion.isWorking,
                        onStay: { Task { await session.deletion.stay() } },
                        onContinue: { Task { await session.deletion.continueLettingGo() } }
                    )
                    .appearance(settings)
                    .privacyCover()
                }
            }
            .overlay(alignment: .top) {
                if let banner = session.deletion.banner {
                    DeletionBanner(
                        text: banner,
                        onDismiss: { session.deletion.clearBanner() },
                        expire: { await session.deletion.expireBanner(banner, after: .seconds(8)) }
                    )
                        .transition(.opacity)
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch session.screen {
        case .notConfigured:
            NotConfiguredScreen()
        case .starting:
            LogoScreen()
        case .signIn:
            SignInScreen(
                error: session.signInError,
                isWorking: session.isWorking,
                onSignIn: { email, password in
                    Task { await session.signIn(email: email, password: password) }
                },
                oauthProvider: session.oauthProvider,
                onOAuth: { provider in Task { await session.signIn(with: provider) } }
            )
        case .setUp:
            SetupScreen(
                step: session.setupStep,
                recoveryKey: session.setupRecoveryKey,
                wordPositions: session.setupWordPositions ?? [],
                error: session.setupError,
                isWorking: session.isWorking,
                writeSent: session.setupWriteSent,
                suggestion: SetupSuggestion(
                    text: session.setupSuggestion,
                    onShow: { session.showSetupSuggestion() },
                    onAnother: { session.anotherSetupSuggestion() },
                    onUse: { Task { await session.prepareSetupWithSuggestion() } },
                    onClear: { session.clearSetupSuggestion() }
                ),
                clientOutdated: session.clientOutdated,
                isCheckingClientVersion: session.isCheckingClientVersion,
                onCheckClientVersion: { Task { await session.recheckClientVersion() } },
                onContinue: { passphrase, confirmation in
                    Task { await session.prepareSetup(passphrase: passphrase, confirmation: confirmation) }
                },
                onSaved: { session.recoveryKeySaved() },
                onBack: { session.backToPassphrase() },
                onShowAgain: { session.showRecoveryKeyAgain() },
                onSave: { typed in Task { await session.saveSetup(typedRecoveryKey: typed) } },
                onCheckWords: { typed in Task { await session.saveSetup(typedWords: typed) } },
                onSignOut: { Task { await session.requestSignOut() } }
            )
        case .locked:
            Group {
                if let kind = session.biometricOffer, session.biometricStarting {
                    // Face ID is starting by itself: the launch logo stays up, so the
                    // passphrase form never flashes before the prompt.
                    BiometricWaitScreen(
                        kind: kind,
                        isWorking: session.isWorking,
                        onBiometric: { Task { await session.unlockWithBiometrics() } },
                        onUsePassphrase: { session.usePassphraseInsteadOfBiometric() }
                    )
                } else {
                    lockedForm
                }
            }
            // Face ID starts by itself once the screen is in front and the app active: a
            // prompt asked for from the background would fail. The session allows it once
            // per arrival, so the phase changes the prompt itself causes start nothing.
            .task(id: scenePhase == .active && session.biometricOffer != nil) {
                guard scenePhase == .active, session.biometricOffer != nil else { return }
                await session.autoUnlockWithBiometricsIfDue()
            }
        case .newPassphrase:
            NewPassphraseScreen(
                error: session.newPassphraseError,
                isWorking: session.isWorking,
                onSave: { passphrase, confirmation in
                    Task { await session.saveNewPassphrase(passphrase, confirmation: confirmation) }
                },
                onCancel: { session.cancelRecovery() }
            )
        case .unlocked:
            SettingsSheetHost(settings: settings, library: session.library, userId: session.user?.id, deletion: session.deletion, restorer: backupRestorer, accountExport: session.accountExportReader) { openSettings in
                let sync = syncActions
                TimelineView(.everyMinute) { context in
                    LibraryScreen(
                        state: session.library.state,
                        isRefreshing: session.library.isRefreshing,
                        now: context.date,
                        noteForReading: { session.library.noteForReading($0) },
                        onLoad: { await session.loadLibrary() },
                        onLock: { session.lock() },
                        onSignOut: { Task { await session.requestSignOut() } },
                        search: session.library.search,
                        onSettings: openSettings,
                        sync: sync,
                        tagFilter: tagFilter(sync?.actions),
                        viewSwitch: libraryViewSwitch,
                        recoveryReminder: recoveryReminder
                    )
                }
            }
            // Runs once each time the library appears: after every unlock.
            .task { await session.loadLibrary() }
            .recoveryKitSheet(session.recoveryKit, from: .library, settings: settings)
            // "Use Face ID next time?", once, after a passphrase unlock or a setup.
            .alert(
                session.biometricInvite.map(BiometricCopy.inviteTitle) ?? "",
                isPresented: Binding(get: { session.biometricInvite != nil }, set: { _ in }),
                presenting: session.biometricInvite
            ) { kind in
                Button(BiometricCopy.inviteAccept(kind)) {
                    Task { await session.answerBiometricInvite(useBiometric: true) }
                }
                Button(BiometricCopy.inviteDecline, role: .cancel) {
                    Task { await session.answerBiometricInvite(useBiometric: false) }
                }
            } message: { kind in
                Text(BiometricCopy.inviteMessage(kind))
            }
            .alert(
                BiometricCopy.inviteNoteTitle,
                isPresented: Binding(get: { session.biometricInviteNote != nil }, set: { _ in }),
                presenting: session.biometricInviteNote
            ) { _ in
                Button(BiometricCopy.inviteNoteDismiss) { session.dismissBiometricInviteNote() }
            } message: { note in
                Text(note)
            }
            // The Face ID row in settings, reached through the environment.
            .environment(\.biometricSetting, session.biometricSetting.map { state in
                BiometricSettingModel(state: state) { on in Task { await session.setBiometricUnlock(on) } }
            })
            .environment(\.recoveryKeySetting, RecoveryKeySettingModel(
                state: session.recoveryKeyState,
                isOutdated: session.clientOutdated != nil,
                kit: session.recoveryKit,
                refresh: { await session.refreshRecoveryKeyState() }
            ))
        }
    }
}

extension SessionRootView {
    /// The passphrase form. Ticks once a second so a lockout counts down and clears on
    /// its own.
    private var lockedForm: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            UnlockScreen(
                notice: session.unlockNoticeText,
                lockoutSeconds: session.lockoutSecondsRemaining,
                isWorking: session.isWorking,
                usesRecoveryKey: session.unlockMethod == .recoveryKey,
                hasRecoveryKey: session.hasRecoveryKey,
                onUnlock: { passphrase in Task { await session.unlock(passphrase: passphrase) } },
                onUseRecoveryKey: { session.useRecoveryKey() },
                onUsePassphrase: { session.usePassphrase() },
                onRecoveryKey: { recoveryKey in Task { await session.unlock(recoveryKey: recoveryKey) } },
                biometricOffer: session.biometricOffer,
                onBiometric: { Task { await session.unlockWithBiometrics() } },
                onSignOut: { Task { await session.requestSignOut() } }
            )
        }
    }

    /// The library's editing and sync, when the sync host holds an open session for the
    /// signed-in user. Only the test account ever has one.
    private var syncActions: LibrarySyncActions? {
        guard let host = session.sync as? NoteSyncHost, let user = session.user?.id, host.isOpen(for: user),
              let syncSession = host.session else {
            synced.update(nil, keyHolder: session.keyHolder)
            return nil
        }
        let notes = synced.update(syncSession, keyHolder: session.keyHolder)
        let keyHolder = session.keyHolder
        return LibrarySyncActions(
            onNewNote: { notes?.newNote() },
            destination: { id in
                AnyView(Group {
                    if let notes {
                        SyncedNoteDestination(notes: notes, noteId: id, keys: { keyHolder.keys })
                    }
                })
            },
            databaseBehind: syncSession.databaseBehind,
            onCheckAgain: { syncSession.requestFullSync() },
            clientOutdated: syncSession.clientOutdated,
            isCheckingClientVersion: syncSession.isCheckingClientVersion,
            onCheckClientVersion: { Task { await syncSession.checkClientVersionAndResume() } },
            actions: syncSession.databaseBehind == nil ? notes?.actions : nil,
            status: notes?.status,
            keptDrafts: notes?.keptDrafts
        )
    }

    /// The restore, for the session that can write: the test account, with its database
    /// not behind the server's.
    private var backupRestorer: BackupRestorer? {
        guard let host = session.sync as? NoteSyncHost, let user = session.user?.id, host.isOpen(for: user),
              let syncSession = host.session, syncSession.databaseBehind == nil else { return nil }
        return synced.update(syncSession, keyHolder: session.keyHolder)?.restorer
    }

    /// The library's line for an account with no recovery key, when it is due.
    private var recoveryReminder: RecoveryReminderActions? {
        guard let user = session.user?.id, case .loaded(let notes, _) = session.library.state,
              RecoveryReminder.isDue(
                  state: session.recoveryKeyState,
                  notes: notes.count,
                  isOutdated: session.clientOutdated != nil,
                  isDismissed: settings.isRecoveryReminderDismissed(for: user)
              )
        else { return nil }
        return RecoveryReminderActions(
            onMake: { Task { await session.recoveryKit.open(from: .library) } },
            onNotNow: { settings.dismissRecoveryReminder(for: user) }
        )
    }

    /// Cards or List, remembered for this account on this device. Read here, so the
    /// library redraws when it changes.
    private var libraryViewSwitch: LibraryViewSwitch? {
        guard let user = session.user?.id else { return nil }
        return LibraryViewSwitch(current: settings.libraryView(for: user)) { settings.setLibraryView($0, for: user) }
    }

    /// The tag filter (172-1). The test account lists every tag; every other account, the
    /// tags its notes carry. It only reads.
    private func tagFilter(_ actions: NoteActions?) -> LibraryTagFilter {
        let library = session.library
        return LibraryTagFilter(
            tags: actions?.tags ?? library.tagsInNotes,
            selected: library.selectedTagIds,
            visibleNotes: library.visibleNotes,
            toggle: { library.toggleTagFilter($0) },
            clear: { library.clearTagFilter() },
            prune: { library.pruneTagFilter(to: $0) }
        )
    }
}

/// Holds the `SyncedNotes` of the current sync session, and retires the old one when the
/// session changes, so a closed session's notes are never flushed or shown again.
@MainActor
final class SyncedNotesHolder {
    private(set) var current: SyncedNotes?

    @discardableResult
    func update(_ session: NoteSyncSession?, keyHolder: VaultKeyHolder) -> SyncedNotes? {
        guard let session, !session.isClosed else {
            current?.retire()
            current = nil
            return nil
        }
        if current?.session !== session || current?.isRetired == true {
            current?.retire()
            current = SyncedNotes(session: session, keyHolder: keyHolder)
        }
        return current
    }
}

extension AppPhase {
    init(_ phase: ScenePhase) {
        switch phase {
        case .active: self = .active
        case .background: self = .background
        default: self = .inactive
        }
    }
}

/// Covers the window whenever the scene is not active (`PrivacyCover`).
struct PrivacyCoverModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.overlay {
            if PrivacyCover.isShown(in: AppPhase(scenePhase)) {
                PrivacyCoverView()
            }
        }
    }
}

extension View {
    func privacyCover() -> some View { modifier(PrivacyCoverModifier()) }
}
