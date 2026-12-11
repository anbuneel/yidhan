import { render, screen, waitFor } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { AppModals, type AppModalsProps } from './AppModals';

// Stubs for lazy modals: these tests check which modals open per scope and which is on top.
vi.mock('./SettingsModal', () => ({
  SettingsModal: () => (
    <dialog open aria-labelledby="settings-stub-title">
      <h2 id="settings-stub-title">Settings</h2>
    </dialog>
  ),
}));
vi.mock('./LettingGoModal', () => ({
  LettingGoModal: () => (
    <dialog open aria-labelledby="letting-go-stub-title">
      <h2 id="letting-go-stub-title">Let go</h2>
    </dialog>
  ),
}));
vi.mock('./TagModal', () => ({
  TagModal: () => (
    <dialog open aria-labelledby="tag-stub-title">
      <h2 id="tag-stub-title">Tag</h2>
    </dialog>
  ),
}));

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({ cancelOffboarding: vi.fn(), signOut: vi.fn() }),
}));

type AccountProps = Extract<AppModalsProps, { scope: 'account' }>;
type EditorProps = Extract<AppModalsProps, { scope: 'editor' }>;
type LibraryProps = Extract<AppModalsProps, { scope: 'library' }>;

function accountProps(overrides: Partial<AccountProps> = {}): AccountProps {
  return {
    scope: 'account',
    theme: 'dark',
    onThemeToggle: vi.fn(),
    notes: [],
    tags: [],
    showSettingsModal: false,
    onCloseSettings: vi.fn(),
    onLetGoClick: vi.fn(),
    sessionSettings: {} as AccountProps['sessionSettings'],
    vaultSettings: {} as AccountProps['vaultSettings'],
    isVaultUnlocked: true,
    onLockVault: vi.fn(),
    onPersistToLocal: vi.fn(),
    showLettingGoModal: false,
    onCloseLettingGo: vi.fn(),
    showSessionTimeoutModal: false,
    onSessionStay: vi.fn(),
    onSessionSignOut: vi.fn(),
    sessionMinutesRemaining: null,
    ...overrides,
  };
}

function editorProps(overrides: Partial<EditorProps> = {}): EditorProps {
  return {
    ...accountProps(),
    scope: 'editor',
    showTagModal: false,
    editingTag: null,
    onCloseTagModal: vi.fn(),
    onSaveTag: vi.fn(),
    onDeleteTag: vi.fn(),
    keys: null,
    activeConflict: null,
    onConflictResolve: vi.fn(),
    onConflictDismiss: vi.fn(),
    ...overrides,
  };
}

function libraryProps(overrides: Partial<LibraryProps> = {}): LibraryProps {
  return {
    ...editorProps(),
    scope: 'library',
    showWelcomeBack: false,
    daysUntilRelease: null,
    onDismissWelcomeBack: vi.fn(),
    importProgress: null,
    backupRestore: { pendingFile: null, error: null, isBusy: false, onSubmit: vi.fn(), onCancel: vi.fn() },
    shouldShowInstallPrompt: false,
    onInstall: vi.fn(),
    onDismissInstall: vi.fn(),
    shouldShowIOSGuide: false,
    onDismissIOSGuide: vi.fn(),
    showShortcutsModal: false,
    onCloseShortcuts: vi.fn(),
    ...overrides,
  };
}

const pendingBackup = (file = new File(['{}'], 'notes.yidhan')) => ({
  pendingFile: file,
  error: null,
  isBusy: false,
  onSubmit: vi.fn(),
  onCancel: vi.fn(),
});

/** A dialog by the id of its title, so the test does not depend on the wording. */
const dialog = (titleId: string) => document.querySelector(`dialog[aria-labelledby="${titleId}"]`);
const findDialog = (titleId: string) => waitFor(() => {
  const found = dialog(titleId);
  expect(found).not.toBeNull();
  return found as Element;
});
const isAfter = (later: Element, earlier: Element) =>
  Boolean(earlier.compareDocumentPosition(later) & Node.DOCUMENT_POSITION_FOLLOWING);

// WelcomeBackPrompt, InstallPrompt and BackupPassphraseModal are lazy chunks (shell-size
// plan A3). They must still open, stack where they did, and open after a remount.
describe('AppModals: the lazy rare modals', () => {
  it('renders none of them while none is asked for', async () => {
    render(<AppModals {...libraryProps()} />);
    // Let any lazy chunk that was wrongly requested arrive.
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(dialog('backup-passphrase-title')).toBeNull();
    expect(dialog('welcome-back-title')).toBeNull();
    expect(dialog('install-prompt-title')).toBeNull();
  });

  it('opens the backup passphrase modal, and again after a remount', async () => {
    const first = render(<AppModals {...libraryProps({ backupRestore: pendingBackup() })} />);
    await findDialog('backup-passphrase-title');
    first.unmount();
    expect(dialog('backup-passphrase-title')).toBeNull();

    render(<AppModals {...libraryProps({ backupRestore: pendingBackup() })} />);
    await findDialog('backup-passphrase-title');
  });

  it('closes the backup modal when the file is no longer pending', async () => {
    const view = render(<AppModals {...libraryProps({ backupRestore: pendingBackup() })} />);
    await findDialog('backup-passphrase-title');
    view.rerender(<AppModals {...libraryProps()} />);
    expect(dialog('backup-passphrase-title')).toBeNull();
  });

  it('puts the backup modal in front of an open Settings dialog', async () => {
    render(<AppModals {...libraryProps({ showSettingsModal: true, backupRestore: pendingBackup() })} />);
    const settings = await findDialog('settings-stub-title');
    const backup = await findDialog('backup-passphrase-title');
    expect(isAfter(backup, settings)).toBe(true);
  });

  it('keeps the session timeout warning in front of the backup modal', async () => {
    render(
      <AppModals
        {...libraryProps({
          backupRestore: pendingBackup(),
          showSessionTimeoutModal: true,
          sessionMinutesRemaining: 2,
        })}
      />
    );
    // Eager: it is there before any lazy chunk arrives.
    const timeout = dialog('session-timeout-title');
    expect(timeout).not.toBeNull();
    const backup = await findDialog('backup-passphrase-title');
    expect(isAfter(timeout as Element, backup)).toBe(true);
  });

  it('opens the welcome-back prompt and the install prompt', async () => {
    render(
      <AppModals
        {...libraryProps({ showWelcomeBack: true, daysUntilRelease: 12, shouldShowInstallPrompt: true })}
      />
    );
    await findDialog('welcome-back-title');
    await findDialog('install-prompt-title');
  });

  it('keeps the import progress overlay eager: it shows at once, with no chunk to wait on', () => {
    render(<AppModals {...libraryProps({ importProgress: { current: 1, total: 4, phase: 'importing' } })} />);
    expect(screen.getByText(/1.*4/)).toBeInTheDocument();
  });
});

describe('AppModals: Settings and account modals outside the library', () => {
  it('opens Settings and Letting Go over the editor, and again after a remount', async () => {
    const first = render(<AppModals {...editorProps({ showSettingsModal: true, showLettingGoModal: true })} />);
    await findDialog('settings-stub-title');
    await findDialog('letting-go-stub-title');
    first.unmount();

    render(<AppModals {...editorProps({ showSettingsModal: true })} />);
    await findDialog('settings-stub-title');
    expect(dialog('letting-go-stub-title')).toBeNull();
  });

  it('opens Settings and Letting Go on signed-in non-library screens (account scope)', async () => {
    render(<AppModals {...accountProps({ showSettingsModal: true, showLettingGoModal: true })} />);
    await findDialog('settings-stub-title');
    await findDialog('letting-go-stub-title');
    expect(dialog('tag-stub-title')).toBeNull();
  });

  it('does not render Settings or Letting Go while closed in editor or account scope', async () => {
    const view = render(<AppModals {...editorProps()} />);
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(dialog('settings-stub-title')).toBeNull();
    expect(dialog('letting-go-stub-title')).toBeNull();
    expect(dialog('tag-stub-title')).toBeNull();

    view.rerender(<AppModals {...accountProps()} />);
    await new Promise((resolve) => setTimeout(resolve, 0));
    expect(dialog('settings-stub-title')).toBeNull();
    expect(dialog('letting-go-stub-title')).toBeNull();
  });

  it('keeps the session timeout warning in front of Settings in editor and account scopes', async () => {
    const view = render(
      <AppModals
        {...editorProps({
          showSettingsModal: true,
          showSessionTimeoutModal: true,
          sessionMinutesRemaining: 2,
        })}
      />
    );
    const editorSettings = await findDialog('settings-stub-title');
    const editorTimeout = dialog('session-timeout-title');
    expect(editorTimeout).not.toBeNull();
    expect(isAfter(editorTimeout as Element, editorSettings)).toBe(true);

    view.rerender(
      <AppModals
        {...accountProps({
          showSettingsModal: true,
          showSessionTimeoutModal: true,
          sessionMinutesRemaining: 2,
        })}
      />
    );
    const accountSettings = await findDialog('settings-stub-title');
    const accountTimeout = dialog('session-timeout-title');
    expect(accountTimeout).not.toBeNull();
    expect(isAfter(accountTimeout as Element, accountSettings)).toBe(true);
  });

  it('still opens TagModal in editor scope', async () => {
    render(<AppModals {...editorProps({ showTagModal: true })} />);
    await findDialog('tag-stub-title');
  });
});
