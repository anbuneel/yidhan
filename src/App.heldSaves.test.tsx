/**
 * The held-save notice on the screens a signed-in reader can open outside the library
 * (#301, item 3). App, its routes and the notice are the real ones. The account, the vault
 * and the sync are fixed values.
 */
import 'fake-indexeddb/auto';
import { act, cleanup, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const state = vi.hoisted(() => ({
  auth: {} as Record<string, unknown>,
  vault: {} as Record<string, unknown>,
}));
vi.mock('./contexts/AuthContext', () => ({ useAuth: () => state.auth }));
vi.mock('./contexts/authState', () => ({ useAuth: () => state.auth, useOptionalAuth: () => state.auth }));
vi.mock('./contexts/EncryptionContext', () => ({ useEncryption: () => state.vault, useOptionalEncryption: () => state.vault }));
vi.mock('./hooks/useSchemaGuard', () => ({
  useSchemaGuard: () => ({
    compatibility: { status: 'compatible' }, isChecking: false, recheck: vi.fn(),
    clientVersion: { status: 'current' }, isCheckingClientVersion: false, recheckClientVersion: vi.fn(),
  }),
}));
vi.mock('./hooks/useNotesSync', () => {
  const sync = {
    notes: [], setNotes: vi.fn(), loading: false, tags: [], setTags: vi.fn(),
    selectedTagIds: [], setSelectedTagIds: vi.fn(), fadedNotesCount: 0, refreshFadedNotesCount: vi.fn(),
    conflicts: [], removeConflict: vi.fn(), dismissConflict: vi.fn(), offerConflicts: vi.fn(),
    triggerSync: vi.fn(), triggerCoalescedSync: vi.fn(), reloadFromStorage: vi.fn(), applyOptimistic: vi.fn(),
  };
  return { useNotesSync: () => sync };
});

import App from './App';
import { heldSaves, resetHeldSaves } from './stores/heldSaves';

const user = { id: 'reader', email: 'reader@example.test', app_metadata: {}, user_metadata: {} };

async function open(path: string) {
  window.history.replaceState(null, '', path);
  render(<App />);
  // App opens the store for this vault session, as it does after an unlock.
  await act(async () => {});
}

async function holdWords() {
  await act(async () => {
    heldSaves.hold({
      key: 'editor-1', noteId: 'n', title: 'Left behind', content: '<p>words</p>',
      baseTitle: '', baseContent: '', attemptedAt: Date.now(), detail: '',
    }, heldSaves.session());
  });
}

beforeEach(() => {
  resetHeldSaves();
  state.auth = {
    user, session: null, loading: false, isPasswordRecovery: false, isDeparting: false, isHydrating: false,
    lateDownloads: 0, daysUntilRelease: null, clearPasswordRecovery: vi.fn(), signOut: vi.fn(), requestSignOut: vi.fn(),
  };
  state.vault = {
    keys: {}, isEncryptionSetup: true, vaultStatus: 'set-up', isUnlocked: true, isRestoringKeys: false,
    lockVault: vi.fn(), persistToLocal: vi.fn(), recoveryScreen: null, setupScreen: false,
  };
});

afterEach(() => {
  cleanup();
  window.history.replaceState(null, '', '/');
});

describe('words held on a screen outside the library', () => {
  it.each(['/changelog', '/privacy', '/support', '/no-such-page'])('%s shows them, with Retry and Copy', async (path) => {
    await open(path);
    await holdWords();
    // The notice is a lazy chunk, which can take a while on a busy machine.
    expect(await screen.findByText(/Left behind/, {}, { timeout: 10_000 })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /Retry/ })).toBeInTheDocument();
    expect(screen.getByRole('button', { name: /^Copy/ })).toBeInTheDocument();
  }, 20_000);

  it('shows nothing when no words are held', async () => {
    await open('/changelog');
    expect(screen.queryByRole('button', { name: /Retry/ })).toBeNull();
  });

  it('holds and shows nothing while the vault is locked', async () => {
    state.vault = { ...state.vault, keys: null, isUnlocked: false };
    await open('/changelog');
    await holdWords();
    expect(heldSaves.getSnapshot()).toHaveLength(0);
    expect(screen.queryByText(/Left behind/)).toBeNull();
  });
});
