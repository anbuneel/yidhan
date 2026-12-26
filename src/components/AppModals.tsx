import { Suspense } from 'react';
import type { Note, Tag, TagColor, Theme } from '../types';
import type { DerivedKeys } from '../lib/encryption';
import { ErrorBoundary } from './ErrorBoundary';
import { SessionTimeoutModal } from './SessionTimeoutModal';
import { EncryptedConflictModal as ConflictModal } from './EncryptedConflictModal';
import { ImportProgressOverlay, type ImportProgress } from './ImportProgressOverlay';
import type { BackupRestore } from '../hooks/useImport';
import { lazyWithRetry } from '../utils/lazyWithRetry';
import type { useSessionSettings } from '../hooks/useSessionSettings';
import type { useVaultSettings } from '../hooks/useVaultSettings';
import type { useSyncEngine } from '../hooks/useSyncEngine';

const IOSInstallGuide = lazyWithRetry(() =>
  import('./IOSInstallGuide').then((m) => ({ default: m.IOSInstallGuide }))
);
const TagModal = lazyWithRetry(() => import('./TagModal').then((m) => ({ default: m.TagModal })));
const SettingsModal = lazyWithRetry(() =>
  import('./SettingsModal').then((m) => ({ default: m.SettingsModal }))
);
const LettingGoModal = lazyWithRetry(() =>
  import('./LettingGoModal').then((m) => ({ default: m.LettingGoModal }))
);
const KeyboardShortcutsModal = lazyWithRetry(() =>
  import('./KeyboardShortcutsModal').then((m) => ({ default: m.KeyboardShortcutsModal }))
);
// Rare, and none of them guards data or sits on the lock path (shell-size plan A3).
// Kept eager on purpose: SessionTimeoutModal and the conflict modal guard data, and
// ImportProgressOverlay shows while an import writes, where a chunk error would make
// the boundary reload the page mid-import.
const WelcomeBackPrompt = lazyWithRetry(() =>
  import('./WelcomeBackPrompt').then((m) => ({ default: m.WelcomeBackPrompt }))
);
const InstallPrompt = lazyWithRetry(() =>
  import('./InstallPrompt').then((m) => ({ default: m.InstallPrompt }))
);
const BackupPassphraseModal = lazyWithRetry(() =>
  import('./BackupPassphraseModal').then((m) => ({ default: m.BackupPassphraseModal }))
);

/**
 * Everything that floats above a signed-in screen.
 *
 * `scope` chooses which slice of the stack belongs to the current screen:
 * - `account`: Settings, Letting Go and session timeout — every signed-in screen
 *   whose header offers Settings (public pages while signed in).
 * - `editor`: adds the tag and conflict modals, which can open while editing a note. The
 *   faded notes use it too: deleting one that is in conflict opens the conflict.
 * - `library`: adds the library-only prompts, import/backup modals and shortcuts list.
 *
 * Stacking order is preserved across all three scopes (for example, the backup
 * passphrase modal sits in front of Settings, and session timeout sits in front of
 * both).
 */

/** Modals available on every signed-in screen that exposes Settings in the header. */
interface AccountModalProps {
  theme: Theme;
  onThemeToggle: () => void;
  notes: Note[];
  tags: Tag[];

  showSettingsModal: boolean;
  onCloseSettings: () => void;
  onLetGoClick: () => void;
  sessionSettings: ReturnType<typeof useSessionSettings>;
  vaultSettings: ReturnType<typeof useVaultSettings>;
  isVaultUnlocked: boolean;
  onLockVault: () => void;
  onPersistToLocal: () => boolean;

  showLettingGoModal: boolean;
  onCloseLettingGo: () => void;

  showSessionTimeoutModal: boolean;
  onSessionStay: () => void;
  onSessionSignOut: () => void;
  sessionMinutesRemaining: number | null;
}

/** Adds the two modals that belong to the library, the editor and the faded notes. */
interface EditorModalProps extends AccountModalProps {
  showTagModal: boolean;
  editingTag: Tag | null;
  onCloseTagModal: () => void;
  onSaveTag: (name: string, color: TagColor) => Promise<void>;
  onDeleteTag: () => Promise<void>;

  keys: DerivedKeys | null;
  activeConflict: ReturnType<typeof useSyncEngine>['conflicts'][number] | null;
  onConflictResolve: (choice: 'local' | 'server' | 'both') => Promise<void>;
  onConflictDismiss: () => void;
}

/** Everything else, which only the library screen has room for. */
interface LibraryModalProps extends EditorModalProps {
  showWelcomeBack: boolean;
  daysUntilRelease: number | null;
  onDismissWelcomeBack: () => void;

  importProgress: ImportProgress | null;

  /** A `.yidhan` backup waiting on the passphrase it was sealed with (item 38). */
  backupRestore: BackupRestore;

  shouldShowInstallPrompt: boolean;
  onInstall: () => Promise<boolean>;
  onDismissInstall: () => void;
  shouldShowIOSGuide: boolean;
  onDismissIOSGuide: () => void;

  showShortcutsModal: boolean;
  onCloseShortcuts: () => void;
}

export type AppModalsProps =
  | ({ scope: 'account' } & AccountModalProps)
  | ({ scope: 'editor' } & EditorModalProps)
  | ({ scope: 'library' } & LibraryModalProps);

export function AppModals(props: AppModalsProps) {
  const editorModals = props.scope !== 'account' && (
    <>
      {props.showTagModal && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <TagModal
              isOpen={props.showTagModal}
              onClose={props.onCloseTagModal}
              onSave={props.onSaveTag}
              onDelete={props.onDeleteTag}
              editingTag={props.editingTag}
              existingTags={props.tags}
            />
          </Suspense>
        </ErrorBoundary>
      )}

      <ConflictModal
        keys={props.keys}
        conflict={props.activeConflict}
        onResolve={props.onConflictResolve}
        onDismiss={props.onConflictDismiss}
      />
    </>
  );

  const settingsModals = (
    <>
      {props.showSettingsModal && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <SettingsModal
              isOpen
              onClose={props.onCloseSettings}
              theme={props.theme}
              onThemeToggle={props.onThemeToggle}
              onLetGoClick={props.onLetGoClick}
              sessionSettings={props.sessionSettings}
              vaultSettings={props.vaultSettings}
              isVaultUnlocked={props.isVaultUnlocked}
              onLockVault={props.onLockVault}
              onPersistToLocal={props.onPersistToLocal}
            />
          </Suspense>
        </ErrorBoundary>
      )}

      {props.showLettingGoModal && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <LettingGoModal
              isOpen
              onClose={props.onCloseLettingGo}
              notes={props.notes}
              tags={props.tags}
            />
          </Suspense>
        </ErrorBoundary>
      )}
    </>
  );

  const sessionTimeout = (
    <SessionTimeoutModal
      isOpen={props.showSessionTimeoutModal}
      onStay={props.onSessionStay}
      onSignOut={props.onSessionSignOut}
      minutesRemaining={props.sessionMinutesRemaining}
    />
  );

  if (props.scope !== 'library') {
    return (
      <>
        {editorModals}
        {settingsModals}
        {sessionTimeout}
      </>
    );
  }

  return (
    <>
      {editorModals}
      {settingsModals}

      {props.showWelcomeBack && props.daysUntilRelease !== null && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <WelcomeBackPrompt
              daysRemaining={props.daysUntilRelease}
              onStay={props.onDismissWelcomeBack}
              onContinue={props.onDismissWelcomeBack}
            />
          </Suspense>
        </ErrorBoundary>
      )}

      {props.importProgress && <ImportProgressOverlay progress={props.importProgress} />}

      {/* Backup passphrase — a `.yidhan` file cannot be read without it (item 38) */}
      {props.backupRestore.pendingFile !== null && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <BackupPassphraseModal
              mode="open"
              isOpen
              error={props.backupRestore.error}
              isBusy={props.backupRestore.isBusy}
              onSubmit={props.backupRestore.onSubmit}
              onCancel={props.backupRestore.onCancel}
            />
          </Suspense>
        </ErrorBoundary>
      )}

      {props.shouldShowInstallPrompt && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <InstallPrompt onInstall={props.onInstall} onDismiss={props.onDismissInstall} />
          </Suspense>
        </ErrorBoundary>
      )}

      {props.shouldShowIOSGuide && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <IOSInstallGuide onDismiss={props.onDismissIOSGuide} />
          </Suspense>
        </ErrorBoundary>
      )}

      {sessionTimeout}

      {props.showShortcutsModal && (
        <ErrorBoundary>
          <Suspense fallback={null}>
            <KeyboardShortcutsModal isOpen onClose={props.onCloseShortcuts} />
          </Suspense>
        </ErrorBoundary>
      )}
    </>
  );
}
