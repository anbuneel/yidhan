/**
 * Item 24: migration to the wrapped master key, through the real provider with
 * real Web Crypto and real Argon2id. Only Supabase and the auth context are faked,
 * by the in-memory `account_vaults` in `src/test/accountVaultServer.ts`.
 *
 * Test ids refer to §5 of docs/plans/2026-09-07-key-migration-and-rotation-design.md.
 */

import { useEffect } from 'react';
import { describe, it, expect, vi, beforeAll, beforeEach } from 'vitest';
import { render, screen, waitFor, fireEvent, act } from '@testing-library/react';
import { webcrypto } from 'node:crypto';

beforeAll(() => {
  if (!globalThis.crypto?.subtle) {
    Object.defineProperty(globalThis, 'crypto', {
      value: webcrypto,
      writable: true,
      configurable: true,
    });
  }
});

const { mockUseAuth, mockReportReliabilityIssue } = vi.hoisted(() => ({
  mockUseAuth: vi.fn(),
  mockReportReliabilityIssue: vi.fn(),
}));

const { server } = await vi.hoisted(async () => {
  const { createVaultServer } = await import('../test/accountVaultServer');
  return { server: createVaultServer() };
});

vi.mock('./AuthContext', () => ({
  useAuth: () => mockUseAuth(),
}));

vi.mock('../lib/supabase', () => ({ supabase: server.client }));

vi.mock('../utils/reliabilityTelemetry', () => ({
  addReliabilityBreadcrumb: vi.fn(),
  reportReliabilityIssue: mockReportReliabilityIssue,
}));

import { EncryptionProvider, useEncryption } from './EncryptionContext';
import {
  createKeyCheck,
  decryptNote,
  deriveKeys,
  encryptNote,
  toBase64,
} from '../lib/encryption';
import type { DerivedKeys, EncryptedNote } from '../lib/encryption';
import { readVaultMetadata } from '../lib/vaultMetadata';
import { forgetVaultCopies } from '../test/accountVaultServer';

const PASSPHRASE = 'correct horse battery staple 42';
const USER_ID = '660e8400-e29b-41d4-a716-446655440001';
const NOTE_ID = '550e8400-e29b-41d4-a716-446655440000';
const LEGACY_SALT = new Uint8Array([9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 1, 2, 3, 4, 5, 6]);

let legacyKeys: DerivedKeys;
let legacyMetadata: Record<string, unknown>;
let noteRow: EncryptedNote;
let latestKeys: DerivedKeys | null = null;

function Harness() {
  const { keys, isUnlocked, unlockWithPassphrase, vaultStatus } = useEncryption();
  useEffect(() => {
    latestKeys = keys;
  }, [keys]);
  return (
    <div>
      <div>{vaultStatus === 'loading' ? 'loading' : isUnlocked ? 'unlocked' : 'locked'}</div>
      <button type="button" onClick={() => { void unlockWithPassphrase(PASSPHRASE); }}>Unlock</button>
    </div>
  );
}

/**
 * Kill the app: unmount it and drop module state, as a new process would. The
 * provider loads the vault modules with import(), so the next open gets fresh
 * copies, including an empty in-flight migration set.
 */
function killApp(app: { unmount: () => void }) {
  app.unmount();
  vi.resetModules();
}

/** Open the app as a fresh process would: auth hands over the server's current user. */
async function openApp() {
  latestKeys = null;
  mockUseAuth.mockReturnValue({ user: server.user() });
  const app = render(
    <EncryptionProvider>
      <Harness />
    </EncryptionProvider>
  );
  await waitFor(() => expect(screen.queryByText('loading')).toBeNull());
  return app;
}

async function unlock() {
  fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
  await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument(), { timeout: 15_000 });
}

function vaultStatus() {
  return readVaultMetadata(server.data.vault).status;
}

function vaultWrites() {
  return server.write.mock.calls.filter(([sent]) => 'vault' in sent.data);
}

async function expectNoteOpens() {
  // latestKeys is set in an effect, which can flush just after the DOM shows "unlocked".
  await waitFor(() => expect(latestKeys).not.toBeNull());
  const keys = latestKeys;
  expect(await decryptNote(NOTE_ID, USER_ID, noteRow, keys!.encryptionKey)).toEqual({
    title: 'Before',
    content: '<p>migration</p>',
  });
  expect(toBase64(keys!.rawEncryptionKey)).toBe(toBase64(legacyKeys.rawEncryptionKey));
  expect(toBase64(keys!.rawHashKey)).toBe(toBase64(legacyKeys.rawHashKey));
}

beforeAll(async () => {
  legacyKeys = await deriveKeys(PASSPHRASE, LEGACY_SALT);
  const check = await createKeyCheck(legacyKeys.encryptionKey, USER_ID);
  legacyMetadata = {
    encryption_salt: toBase64(LEGACY_SALT),
    encryption_key_check: check.keyCheck,
    encryption_key_check_iv: check.keyCheckIv,
    encryption_key_check_version: check.keyCheckVersion,
    encryption_version: 1,
  };
  noteRow = await encryptNote(NOTE_ID, USER_ID, 'Before', '<p>migration</p>', legacyKeys);
}, 30_000);

beforeEach(() => {
  sessionStorage.clear();
  localStorage.clear();
  latestKeys = null;
  server.reset(USER_ID, legacyMetadata);
  mockReportReliabilityIssue.mockReset();
});

describe('wrapped master key migration (item 24)', () => {
  it('migrates an existing account on unlock without touching the legacy fields or any note', async () => {
    const rowBefore = JSON.stringify(noteRow);
    await openApp();
    await unlock();
    await expectNoteOpens();

    await waitFor(() => expect(vaultStatus()).toBe('valid'), { timeout: 15_000 });

    // One write, adding only the vault object (§3.1 step 3).
    expect(vaultWrites()).toHaveLength(1);
    expect(Object.keys(server.data).sort()).toEqual([...Object.keys(legacyMetadata), 'vault'].sort());
    for (const [field, value] of Object.entries(legacyMetadata)) {
      expect(server.data[field]).toBe(value);
    }
    // 24-T2: nothing about the note row changed.
    expect(JSON.stringify(noteRow)).toBe(rowBefore);
  }, 30_000);

  it('24-T3: a migration killed mid-write leaves the account usable and completes on the next unlock', async () => {
    // The write never returns: the app is killed while it is in flight.
    server.write.mockImplementationOnce(() => new Promise(() => {}));
    const first = await openApp();
    await unlock();
    await expectNoteOpens();
    await waitFor(() => expect(server.write).toHaveBeenCalledTimes(1), { timeout: 15_000 });
    killApp(first);
    // Killing the app closes the tab, which clears sessionStorage.
    sessionStorage.clear();
    expect(vaultStatus()).toBe('absent');

    // Reopen: legacy unlock still works, and this time the migration lands.
    await openApp();
    await unlock();
    await expectNoteOpens();
    await waitFor(() => expect(vaultStatus()).toBe('valid'), { timeout: 15_000 });
  }, 60_000);

  it('24-T3: a migration whose write fails leaves the account unlocked and retries on the next unlock', async () => {
    server.write.mockImplementationOnce(async () => ({ data: null, error: { message: 'offline', code: '' } }));
    const first = await openApp();
    await unlock();
    await expectNoteOpens();
    await waitFor(() => expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
      expect.objectContaining({ message: 'Vault migration to wrapped master key failed' }),
      expect.anything()
    ), { timeout: 15_000 });
    expect(vaultStatus()).toBe('absent');
    expect(screen.getByText('unlocked')).toBeInTheDocument();
    killApp(first);
    sessionStorage.clear();

    await openApp();
    await unlock();
    await waitFor(() => expect(vaultStatus()).toBe('valid'), { timeout: 15_000 });
    await expectNoteOpens();
  }, 60_000);

  it('24-T4: a write that landed but reported an error is not repeated, and the next unlock unwraps', async () => {
    server.write.mockImplementationOnce(async (sent) => {
      server.apply(sent);
      return { data: null, error: { message: 'network error after commit', code: '' } };
    });
    const first = await openApp();
    await unlock();
    await waitFor(() => expect(server.write).toHaveBeenCalledTimes(1), { timeout: 15_000 });
    expect(vaultStatus()).toBe('valid');
    killApp(first);
    // A fresh tab: no session restore, so "unlocked" below can only come from the passphrase.
    sessionStorage.clear();

    // Break the legacy key-check on the "server": only the vault can open it now.
    // This proves the second unlock used the unwrap path.
    server.data = { ...server.data, encryption_key_check: (await createKeyCheck(
      (await deriveKeys('some other passphrase 77', LEGACY_SALT)).encryptionKey,
      USER_ID
    )).keyCheck };

    await openApp();
    await unlock();
    await expectNoteOpens();
    // Give a stray migration time to run; there must not be one.
    await act(async () => { await new Promise((r) => setTimeout(r, 50)); });
    expect(vaultWrites()).toHaveLength(1);
  }, 60_000);

  it('24-T5: a refresh on a migrated account restores only after verifying K against the vault key-check', async () => {
    const first = await openApp();
    await unlock();
    await waitFor(() => expect(vaultStatus()).toBe('valid'), { timeout: 15_000 });
    killApp(first);

    // Refresh: sessionStorage holds K. It verifies against the vault key-check.
    await openApp();
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument(), { timeout: 15_000 });
    await expectNoteOpens();
  }, 60_000);

  it('a refresh on a migrated account does not unlock with a key the vault key-check rejects', async () => {
    const first = await openApp();
    await unlock();
    await waitFor(() => expect(vaultStatus()).toBe('valid'), { timeout: 15_000 });
    killApp(first);

    // Replace the vault key-check with one under a different key. The legacy
    // key-check still matches the stored session key, but a migrated account
    // must verify against the vault (§1.2), so the restore has to fail closed.
    const vault = server.data.vault as Record<string, unknown>;
    const other = await createKeyCheck((await deriveKeys('some other passphrase 77', LEGACY_SALT)).encryptionKey, USER_ID);
    server.data = { ...server.data, vault: { ...vault, keyCheck: other.keyCheck, keyCheckIv: other.keyCheckIv } };
    forgetVaultCopies();

    await openApp();
    await waitFor(() => expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
      expect.objectContaining({ message: 'Vault session keys failed key-check' })
    ), { timeout: 15_000 });
    expect(screen.getByText('locked')).toBeInTheDocument();
    expect(sessionStorage.getItem(`yidhan-${USER_ID}-vault-session`)).toBeNull();
  }, 60_000);

  it('a restore never migrates: without the passphrase there is no KEK', async () => {
    const first = await openApp();
    // Unlock with the first write failing, so the account stays unmigrated but
    // sessionStorage holds K.
    server.write.mockImplementationOnce(async () => ({ data: null, error: { message: 'offline', code: '' } }));
    await unlock();
    await waitFor(() => expect(server.write).toHaveBeenCalledTimes(1), { timeout: 15_000 });
    killApp(first);
    server.write.mockClear();

    await openApp();
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument(), { timeout: 15_000 });
    await act(async () => { await new Promise((r) => setTimeout(r, 50)); });
    expect(vaultWrites()).toHaveLength(0);
    expect(vaultStatus()).toBe('absent');
  }, 60_000);
});
