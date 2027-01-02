import { fireEvent, render, screen } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { ComponentProps } from 'react';
import type { DerivedKeys } from './lib/encryption';
import type { Note } from './types';
import { createMockNote } from './test/factories';

const mocks = vi.hoisted(() => ({
  notes: [] as Note[],
  reloadFromStorage: vi.fn().mockResolvedValue({ status: 'applied', notes: [] }),
  setNotes: vi.fn(),
  setTags: vi.fn(),
  setSelectedTagIds: vi.fn(),
  refreshFadedNotesCount: vi.fn().mockResolvedValue(undefined),
  triggerSync: vi.fn().mockResolvedValue(undefined),
  triggerCoalescedSync: vi.fn(),
  applyOptimistic: vi.fn((_update: (prev: Note[]) => Note[], write: () => Promise<unknown>) => write()),
  chapterSectionRenders: 0,
  capturedOnRetryLockedNote: [] as Array<(() => void) | undefined>,
  capturedOnNoteDelete: [] as Array<unknown>,
}));

const MOCK_USER = { id: 'user-1', email: 'reader@example.com' };
const MOCK_KEYS = {} as DerivedKeys;

const AUTH_STATE = {
  user: MOCK_USER,
  loading: false,
  isPasswordRecovery: false,
  clearPasswordRecovery: vi.fn(),
  isDeparting: false,
  daysUntilRelease: 0,
  isHydrating: false,
  lateDownloads: 0,
  signOut: vi.fn(),
  requestSignOut: vi.fn(),
};

const ENCRYPTION_STATE = {
  keys: MOCK_KEYS,
  isEncryptionSetup: true,
  vaultStatus: 'ready',
  isUnlocked: true,
  isRestoringKeys: false,
  lockVault: vi.fn(),
  persistToLocal: vi.fn(),
  recoveryScreen: false,
  setupScreen: false,
};

vi.mock('./contexts/AuthContext', () => ({
  useAuth: () => AUTH_STATE,
  useOptionalAuth: () => AUTH_STATE,
}));

vi.mock('./contexts/authState', () => ({
  useOptionalAuth: () => AUTH_STATE,
}));

vi.mock('./contexts/EncryptionContext', () => ({
  useEncryption: () => ENCRYPTION_STATE,
  useOptionalEncryption: () => ENCRYPTION_STATE,
}));

vi.mock('./hooks/useNetworkStatus', () => ({ useNetworkStatus: () => {} }));
vi.mock('./hooks/useSchemaGuard', () => ({
  useSchemaGuard: () => ({
    compatibility: { status: 'compatible' },
    isChecking: false,
    recheck: vi.fn(),
    clientVersion: { status: 'current' },
    isCheckingClientVersion: false,
    recheckClientVersion: vi.fn(),
  }),
}));

vi.mock('./hooks/useNotesSync', () => ({
  useNotesSync: () => ({
    notes: mocks.notes,
    setNotes: mocks.setNotes,
    loading: false,
    tags: [],
    setTags: mocks.setTags,
    selectedTagIds: [],
    setSelectedTagIds: mocks.setSelectedTagIds,
    fadedNotesCount: 0,
    refreshFadedNotesCount: mocks.refreshFadedNotesCount,
    conflicts: [],
    removeConflict: vi.fn(),
    dismissConflict: vi.fn(),
    offerConflicts: vi.fn(),
    triggerSync: mocks.triggerSync,
    triggerCoalescedSync: mocks.triggerCoalescedSync,
    reloadFromStorage: mocks.reloadFromStorage,
    applyOptimistic: mocks.applyOptimistic,
  }),
}));

vi.mock('./hooks/useInstallPrompt', () => ({
  useInstallPrompt: () => ({
    shouldShowPrompt: false,
    triggerInstall: vi.fn(),
    dismissPrompt: vi.fn(),
    trackNoteCreated: vi.fn(),
    shouldShowIOSGuide: false,
    dismissIOSGuide: vi.fn(),
  }),
}));

vi.mock('./hooks/useShareTarget', () => ({
  useShareTarget: () => ({
    sharedData: null,
    clearSharedData: vi.fn(),
    hasStoredShare: false,
  }),
}));

vi.mock('./hooks/useSessionGuards', () => ({
  useSessionGuards: () => ({
    sessionSettings: { timeoutMinutes: 30, idleLockEnabled: false },
    vaultSettings: { rememberBrowser: false },
    showSessionTimeoutModal: false,
    sessionMinutesRemaining: 30,
    handleSessionStay: vi.fn(),
    handleSessionSignOut: vi.fn(),
  }),
}));

vi.mock('./hooks/useImport', () => ({
  useImport: () => ({
    importProgress: null,
    handleExportJSON: vi.fn(),
    handleExportMarkdown: vi.fn(),
    handleImportFile: vi.fn(),
    backupRestore: null,
  }),
}));

vi.mock('./hooks/useDemoMigration', () => ({ useDemoMigration: () => {} }));
vi.mock('./hooks/useShareTargetNote', () => ({ useShareTargetNote: () => {} }));
vi.mock('./hooks/useEditorWarmup', () => ({ useEditorWarmup: () => {} }));
vi.mock('./hooks/useFadedNotes', () => ({
  useFadedNotes: () => ({
    fadedNotes: [],
    loadingFadedNotes: false,
    reloadFadedNotes: vi.fn(),
    handleRestoreFadedNote: vi.fn(),
    handlePermanentDeleteNote: vi.fn(),
    handlePermanentDeleteAll: vi.fn(),
  }),
}));

vi.mock('./hooks/useSyncActions', () => ({
  useSyncActions: () => ({
    activeConflict: null,
    isRetryingBlockedChanges: false,
    handleConflictResolve: vi.fn(),
    handleConflictDismiss: vi.fn(),
    handleRefresh: vi.fn(),
    handleRetryBlockedChanges: vi.fn(),
  }),
}));

vi.mock('./hooks/useTagActions', () => ({
  useTagActions: () => ({
    showTagModal: false,
    editingTag: null,
    handleTagToggle: vi.fn(),
    handleClearTagFilter: vi.fn(),
    handleAddTag: vi.fn(),
    handleEditTag: vi.fn(),
    handleSaveTag: vi.fn(),
    handleDeleteTag: vi.fn(),
    handleCloseTagModal: vi.fn(),
    handleNoteTagToggle: vi.fn(),
  }),
}));

vi.mock('./components/Header', () => ({
  Header: ({ onThemeToggle }: { onThemeToggle: () => void }) => (
    <button type="button" onClick={onThemeToggle}>
      Toggle theme
    </button>
  ),
}));

vi.mock('./components/TagFilterBar', () => ({ TagFilterBar: () => null }));
vi.mock('./components/Footer', () => ({ Footer: () => null }));
vi.mock('./components/AppModals', () => ({ AppModals: () => null }));

// Transparent wrapper around Masonry: renders if and only if ChapterSection's render body runs
// (i.e. when ChapterSection's React.memo comparator did not bail out).
vi.mock('react-masonry-css', async (importOriginal) => {
  const actual = await importOriginal<typeof import('react-masonry-css')>();
  const ActualMasonry = actual.default;
  return {
    default: (props: ComponentProps<typeof ActualMasonry>) => {
      mocks.chapterSectionRenders += 1;
      return <ActualMasonry {...props} />;
    },
  };
});

// Transparent wrapper around the real LibraryScreen to record callback identities passed from App.
vi.mock('./components/LibraryScreen', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./components/LibraryScreen')>();
  return {
    LibraryScreen: (props: ComponentProps<typeof actual.LibraryScreen>) => {
      mocks.capturedOnRetryLockedNote.push(props.library.onRetryLockedNote);
      mocks.capturedOnNoteDelete.push(props.library.onNoteDelete);
      return <actual.LibraryScreen {...props} />;
    },
  };
});

import App from './App';

describe('App library ChapterSection memoization', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mocks.chapterSectionRenders = 0;
    mocks.capturedOnRetryLockedNote = [];
    mocks.capturedOnNoteDelete = [];
    const now = new Date();
    const twoMonthsAgo = new Date(now.getFullYear(), now.getMonth() - 2, 15);
    mocks.notes = [
      createMockNote({ id: 'pinned-1', title: 'Pinned note', pinned: true, updatedAt: now, createdAt: now }),
      createMockNote({ id: 'note-1', title: 'Morning thoughts', updatedAt: now, createdAt: now }),
      createMockNote({ id: 'locked-1', title: '', content: '', decryptionFailed: true, updatedAt: now, createdAt: now }),
      createMockNote({ id: 'older-1', title: 'Older note', updatedAt: twoMonthsAgo, createdAt: twoMonthsAgo }),
    ];
  });

  it('keeps ChapterSection memoized and callbacks stable across unrelated App re-renders', () => {
    render(<App fromPublicShell />);

    const rendersAfterMount = mocks.chapterSectionRenders;
    // Three open chapters: Pinned, This week, and the earlier month.
    expect(rendersAfterMount).toBe(3);

    const toggleTheme = screen.getByRole('button', { name: 'Toggle theme' });
    for (let i = 0; i < 5; i += 1) {
      fireEvent.click(toggleTheme);
    }

    const extraChapterRenders = mocks.chapterSectionRenders - rendersAfterMount;
    const distinctRetryHandlers = new Set(mocks.capturedOnRetryLockedNote).size;
    const distinctDeleteHandlers = new Set(mocks.capturedOnNoteDelete).size;

    expect(extraChapterRenders).toBe(0);
    expect(distinctRetryHandlers).toBe(1);
    expect(distinctDeleteHandlers).toBe(1);
  });

  it('still invokes retryLockedNotes when Try again is clicked on a locked note', () => {
    render(<App fromPublicShell />);

    fireEvent.click(screen.getByRole('button', { name: 'Try again' }));
    expect(mocks.reloadFromStorage).toHaveBeenCalledTimes(1);
  });
});
