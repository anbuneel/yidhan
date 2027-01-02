/**
 * Item 26: the recovery kit, through the real provider with real Web Crypto and
 * real Argon2id. Only Supabase and the auth context are faked, by the in-memory
 * `account_vaults` in `src/test/accountVaultServer.ts`. It has no other table, so any
 * note write would throw: that is part of 26-T4.
 *
 * Test ids refer to §5 of docs/plans/2026-09-07-key-migration-and-rotation-design.md.
 */

import { useEffect } from 'react';
import { describe, it, expect, vi, beforeAll, beforeEach } from 'vitest';
import { render, waitFor, act } from '@testing-library/react';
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

const { mockUseAuth, mockReportReliabilityIssue, mockAddBreadcrumb } = vi.hoisted(() => ({
  mockUseAuth: vi.fn(),
  mockReportReliabilityIssue: vi.fn(),
  mockAddBreadcrumb: vi.fn(),
}));

const { server } = await vi.hoisted(async () => {
  const { createVaultServer } = await import('../test/accountVaultServer');
  return { server: createVaultServer() };
});

vi.mock('./AuthContext', () => ({
  useAuth: () => mockUseAuth(),
}));

vi.mock('../lib/supabase', () => ({ supabase: server.client, ownTable: server.ownTable }));

vi.mock('../utils/reliabilityTelemetry', () => ({
  addReliabilityBreadcrumb: mockAddBreadcrumb,
  reportReliabilityIssue: mockReportReliabilityIssue,
}));

// The real lazy Argon2id, wrapped so a test can make one call fail the way a
// missing hash-wasm chunk does (item 61, step 7).
vi.mock('../lib/argon2', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../lib/argon2')>();
  return { ...actual, deriveArgon2id: vi.fn(actual.deriveArgon2id) };
});

import { MOVED_METADATA } from '../test/accountVaultServer';
import { EncryptionProvider, useEncryption } from './EncryptionContext';
import type { PreparedRecoveryKit } from './EncryptionContext';
import { createKeyCheck, decryptNote, deriveKeys, encryptNote, toBase64, verifyKeyCheck } from '../lib/encryption';
import type { DerivedKeys, EncryptedNote } from '../lib/encryption';
import { buildMigratedVault, copyMasterKey } from '../lib/vaultKey';
import { readVaultMetadata } from '../lib/vaultMetadata';
import { resetClientVersionForTests } from '../services/schemaVersion';
import { deriveArgon2id, KdfCancelledError, KdfLoadError } from '../lib/argon2';
import type { VaultMetadata } from '../lib/vaultMetadata';

const PASSPHRASE = 'correct horse battery staple 42';
const NEW_PASSPHRASE = 'a quiet harbour at dawn 7';
const USER_ID = '660e8400-e29b-41d4-a716-446655440001';
const NOTE_ID = '550e8400-e29b-41d4-a716-446655440000';
const LEGACY_SALT = new Uint8Array([9, 8, 7, 6, 5, 4, 3, 2, 1, 0, 1, 2, 3, 4, 5, 6]);

let legacyKeys: DerivedKeys;
let legacyMetadata: Record<string, unknown>;
let migratedVault: VaultMetadata;
let noteRow: EncryptedNote;
/** The provider's current value, updated after every render. */
const h = { ctx: null as unknown as ReturnType<typeof useEncryption> };

function Harness() {
  const value = useEncryption();
  useEffect(() => {
    h.ctx = value;
  });
  return null;
}

async function openApp() {
  mockUseAuth.mockReturnValue({ user: server.user() });
  const app = render(
    <EncryptionProvider>
      <Harness />
    </EncryptionProvider>
  );
  // The first read has answered: nothing below runs on the boot screen.
  await waitFor(() => expect(h.ctx.vaultStatus).not.toBe('loading'));
  return app;
}

/** Hand the provider the server's current user, as AuthContext does on USER_UPDATED. */
function refreshAuth(app: Awaited<ReturnType<typeof openApp>>) {
  mockUseAuth.mockReturnValue({ user: server.user() });
  app.rerender(
    <EncryptionProvider>
      <Harness />
    </EncryptionProvider>
  );
}

function serverVault(): VaultMetadata {
  const read = readVaultMetadata(server.data.vault);
  if (read.status !== 'valid') throw new Error(`vault is ${read.status}`);
  return read.vault;
}

async function makeKit(replace = false): Promise<string> {
  let kit!: PreparedRecoveryKit;
  await act(async () => { kit = await h.ctx.prepareRecoveryKit({ replace }); });
  const displayKey = kit.displayKey;
  await act(async () => { await kit.commit(); });
  return displayKey;
}

async function expectKeysOpenNote(keys: DerivedKeys | null) {
  expect(keys).not.toBeNull();
  expect(await decryptNote(NOTE_ID, USER_ID, noteRow, keys!.encryptionKey)).toEqual({
    title: 'Before',
    content: '<p>recovery</p>',
  });
  expect(toBase64(keys!.rawEncryptionKey)).toBe(toBase64(legacyKeys.rawEncryptionKey));
  expect(toBase64(keys!.rawHashKey)).toBe(toBase64(legacyKeys.rawHashKey));
}

/** Every string telemetry was handed, for the "never logged" check. */
function telemetryText(): string {
  return JSON.stringify([
    mockReportReliabilityIssue.mock.calls.map(([event, err]) => [event, err instanceof Error ? err.message : err]),
    mockAddBreadcrumb.mock.calls,
  ]);
}

/** A passphrase unlock as a fresh tab would do it: no session to restore. */
async function freshPassphraseUnlock(passphrase: string): Promise<boolean> {
  sessionStorage.clear();
  const app = await openApp();
  let ok = false;
  await act(async () => { ok = await h.ctx.unlockWithPassphrase(passphrase); });
  app.unmount();
  return ok;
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
  migratedVault = await buildMigratedVault({
    passphrase: PASSPHRASE,
    master: copyMasterKey(legacyKeys),
    legacySalt: LEGACY_SALT,
    userId: USER_ID,
    legacyKeyCheck: { keyCheck: check.keyCheck, keyCheckIv: check.keyCheckIv, keyCheckVersion: 2 },
  });
  noteRow = await encryptNote(NOTE_ID, USER_ID, 'Before', '<p>recovery</p>', legacyKeys);
}, 30_000);

beforeEach(() => {
  sessionStorage.clear();
  localStorage.clear();
  server.reset(USER_ID, { ...legacyMetadata, vault: migratedVault });
  mockReportReliabilityIssue.mockReset();
  mockAddBreadcrumb.mockReset();
});

describe('recovery kit (item 26)', () => {
  it('26-T2 + 26-T4: kit, forgotten passphrase, recovery key, new passphrase; the old wrap is gone and no note changed', async () => {
    const rowBefore = JSON.stringify(noteRow);
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(h.ctx.recoveryScreen).toBe('offer');

    const recoveryKey = await makeKit();
    expect(serverVault().recoveryWrap?.recoveryVersion).toBe(1);
    const oldVault = serverVault();

    // Forget the passphrase: lock, then unlock with the recovery key.
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    let status = '';
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(status).toBe('ok');
    // Verified, but held back until the new passphrase is saved.
    expect(h.ctx.recoveryScreen).toBe('reset');
    expect(h.ctx.isUnlocked).toBe(false);
    expect(h.ctx.keys).toBeNull();
    expect(sessionStorage.length).toBe(0);

    await act(async () => { await h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE); });
    expect(h.ctx.recoveryScreen).not.toBe('reset');
    expect(h.ctx.isUnlocked).toBe(true);
    await expectKeysOpenNote(h.ctx.keys);
    // A lock after the recovery shows the unlock screen, not the boot screen.
    act(() => h.ctx.lockVault('manual'));
    expect(h.ctx.isRestoringKeys).toBe(false);
    refreshAuth(app);
    await act(async () => { await h.ctx.unlockWithPassphrase(NEW_PASSPHRASE); });
    expect(h.ctx.isUnlocked).toBe(true);

    // §2.1: one write, both versions advanced, the recovery wrap carried over.
    const newVault = serverVault();
    expect(newVault.wrapVersion).toBe(oldVault.wrapVersion + 1);
    expect(newVault.keyCheckVersion).toBe(oldVault.keyCheckVersion + 1);
    expect(newVault.wrappedKey).not.toBe(oldVault.wrappedKey);
    expect(newVault.recoveryWrap).toEqual(oldVault.recoveryWrap);
    // The salt stays; the legacy key-check is a retired one now.
    const resetWrite = server.write.mock.calls.at(-1)![0].data;
    expect(resetWrite.encryption_salt).toBe(legacyMetadata.encryption_salt);
    expect(resetWrite.encryption_key_check).not.toBe(legacyMetadata.encryption_key_check);
    app.unmount();

    // The old passphrase no longer opens, on the vault or on the legacy fallback.
    expect(await freshPassphraseUnlock(PASSPHRASE)).toBe(false);
    // An old client derives from encryption_salt: the retired key-check rejects it.
    const derivedOld = await deriveKeys(PASSPHRASE, LEGACY_SALT);
    expect(await verifyKeyCheck(
      derivedOld.encryptionKey,
      server.data.encryption_key_check as string,
      server.data.encryption_key_check_iv as string,
      USER_ID,
      2
    )).toBe(false);
    // The new passphrase opens.
    expect(await freshPassphraseUnlock(NEW_PASSPHRASE)).toBe(true);

    // The recovery key still opens.
    sessionStorage.clear();
    await openApp();
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(status).toBe('ok');

    // 26-T4: nothing about the note row changed.
    expect(JSON.stringify(noteRow)).toBe(rowBefore);
    // The key never reached telemetry.
    expect(telemetryText()).not.toContain(recoveryKey);
    expect(telemetryText()).not.toContain(recoveryKey.replace(/-/g, ''));
  }, 90_000);

  it('26-T3: the key is shown once; after saving, nothing can show it again', async () => {
    await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    let kit!: PreparedRecoveryKit;
    await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
    const recoveryKey = kit.displayKey;
    await act(async () => { await kit.commit(); });

    // A second save of the same kit is refused: it was put away.
    await expect(kit.commit()).rejects.toThrow();
    // Not stored anywhere on the device, nor on the server.
    const stored = JSON.stringify({ ...sessionStorage, ...localStorage }) + JSON.stringify(server.data);
    expect(stored).not.toContain(recoveryKey);
    expect(stored).not.toContain(recoveryKey.replace(/-/g, ''));
    // The context holds no copy of it.
    expect(JSON.stringify(h.ctx)).not.toContain(recoveryKey);
    expect(Object.keys(h.ctx).some((name) => /displayKey|getRecoveryKey/.test(name))).toBe(false);
  }, 30_000);

  it('a kit that is never confirmed writes nothing', async () => {
    await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    let kit!: PreparedRecoveryKit;
    await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
    kit.discard();
    await expect(kit.commit()).rejects.toThrow();
    expect(server.write).not.toHaveBeenCalled();
    expect(serverVault().recoveryWrap).toBeUndefined();
  }, 30_000);

  it('a new kit replaces the old one, and the old key stops opening', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const first = await makeKit();
    const second = await makeKit(true);
    expect(serverVault().recoveryWrap?.recoveryVersion).toBe(2);
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    let status = '';
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(first); });
    expect(status).toBe('wrong');
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(second); });
    expect(status).toBe('ok');
  }, 30_000);

  it('does not offer a recovery key after a restore, after a recovery unlock, or when one exists', async () => {
    let app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(h.ctx.recoveryScreen).toBe('offer');
    // A lock clears the offer: it never shows over the unlock screen.
    act(() => h.ctx.lockVault('auto-lock'));
    expect(h.ctx.recoveryScreen).toBeNull();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(h.ctx.recoveryScreen).toBe('offer');
    act(() => h.ctx.dismissRecoveryKeyOffer());
    expect(h.ctx.recoveryScreen).not.toBe('offer');
    const recoveryKey = await makeKit();
    app.unmount();

    // A refresh restores from sessionStorage: no passphrase, no offer.
    app = await openApp();
    await waitFor(() => expect(h.ctx.isUnlocked).toBe(true));
    expect(h.ctx.recoveryScreen).not.toBe('offer');
    app.unmount();

    // A passphrase unlock on an account that already has one: no offer.
    sessionStorage.clear();
    app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(h.ctx.recoveryScreen).not.toBe('offer');

    // A recovery unlock: no offer.
    act(() => h.ctx.lockVault('manual'));
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    await act(async () => { await h.ctx.setPassphraseAfterRecovery(PASSPHRASE); });
    expect(h.ctx.isUnlocked).toBe(true);
    expect(h.ctx.recoveryScreen).not.toBe('offer');
  }, 90_000);

  it('an account that has not migrated migrates first, then saves the recovery key', async () => {
    server.reset(USER_ID, legacyMetadata);
    await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(h.ctx.recoveryScreen).toBe('offer');
    // prepareRecoveryKit waits for the migration this unlock started.
    const recoveryKey = await makeKit();
    const vault = serverVault();
    expect(vault.recoveryWrap).toBeDefined();
    const writes = server.write.mock.calls.map(([sent]) => sent.data.vault as VaultMetadata);
    expect(writes[0].recoveryWrap).toBeUndefined();
    expect(writes[1].recoveryWrap).toBeDefined();
    expect(recoveryKey).toMatch(/^([A-Z2-7]{4}-){12}[A-Z2-7]{4}$/);
  }, 60_000);

  it('refuses a wrong, malformed or absent recovery key without unlocking', async () => {
    const app = await openApp();
    let status = '';
    // No recovery wrap on the account yet.
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey('AAAA-'.repeat(12) + 'AAAA'); });
    expect(status).toBe('unavailable');

    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    await makeKit();
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);

    await act(async () => { status = await h.ctx.unlockWithRecoveryKey('not a key'); });
    expect(status).toBe('invalid');
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey('AAAA-'.repeat(12) + 'AAAA'); });
    expect(status).toBe('wrong');
    expect(h.ctx.recoveryScreen).not.toBe('reset');
    expect(h.ctx.isUnlocked).toBe(false);
  }, 30_000);

  it('a failed reset write changes nothing: the old passphrase and the recovery key both still open', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    const before = JSON.stringify(server.data);
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });

    server.write.mockImplementationOnce(async () => ({ data: null, error: { message: 'offline', code: '' } }));
    await act(async () => {
      await expect(h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE)).rejects.toMatchObject({ code: 'unconfirmed' });
    });
    // Still pending, still locked, nothing on the server moved.
    expect(h.ctx.recoveryScreen).toBe('reset');
    expect(h.ctx.isUnlocked).toBe(false);
    expect(JSON.stringify(server.data)).toBe(before);
    app.unmount();

    expect(await freshPassphraseUnlock(PASSPHRASE)).toBe(true);
    sessionStorage.clear();
    await openApp();
    let status = '';
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(status).toBe('ok');
  }, 60_000);

  it('a reset write that landed but reported an error is recognised on retry', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    const wrapVersion = serverVault().wrapVersion;
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });

    server.write.mockImplementationOnce(async (sent) => {
      server.apply(sent);
      return { data: null, error: { message: 'network error after commit', code: '' } };
    });
    await act(async () => {
      await expect(h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE)).rejects.toMatchObject({ code: 'unconfirmed' });
    });
    expect(serverVault().wrapVersion).toBe(wrapVersion + 1);
    // The retry finds its own write and builds on it rather than calling it a conflict.
    await act(async () => { await h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE); });
    expect(h.ctx.isUnlocked).toBe(true);
    expect(serverVault().wrapVersion).toBe(wrapVersion + 2);
    app.unmount();
    expect(await freshPassphraseUnlock(NEW_PASSPHRASE)).toBe(true);
    expect(await freshPassphraseUnlock(PASSPHRASE)).toBe(false);
  }, 90_000);

  it('a passphrase changed on another device in the meantime is not overwritten', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });

    // Another device re-wraps: a different wrappedKey at the next version.
    const other = structuredClone(server.data.vault) as Record<string, unknown>;
    other.wrapVersion = (other.wrapVersion as number) + 1;
    other.wrappedKey = btoa(String.fromCharCode(...new Uint8Array(80).fill(3)));
    server.data = { ...server.data, vault: other };
    const before = JSON.stringify(server.data);

    await act(async () => {
      await expect(h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE)).rejects.toMatchObject({ code: 'changed' });
    });
    expect(JSON.stringify(server.data)).toBe(before);
    // Still pending, so the screen can say why; trying again does not overwrite either.
    expect(h.ctx.recoveryScreen).toBe('reset');
    expect(h.ctx.isUnlocked).toBe(false);
    await act(async () => {
      await expect(h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE)).rejects.toMatchObject({ code: 'changed' });
    });
    expect(JSON.stringify(server.data)).toBe(before);
    // Cancel leaves the recovery and drops the held keys.
    act(() => h.ctx.cancelRecovery());
    expect(h.ctx.recoveryScreen).not.toBe('reset');
    expect(h.ctx.isUnlocked).toBe(false);
  }, 60_000);

  it('a lock while the reset is pending drops the held keys', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(h.ctx.recoveryScreen).toBe('reset');
    act(() => h.ctx.lockVault('manual'));
    expect(h.ctx.recoveryScreen).not.toBe('reset');
    await act(async () => {
      await expect(h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE)).rejects.toThrow();
    });
    expect(h.ctx.isUnlocked).toBe(false);
  }, 30_000);

  it('the new passphrase must meet the passphrase policy', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    const writes = server.write.mock.calls.length;
    await act(async () => {
      await expect(h.ctx.setPassphraseAfterRecovery('short')).rejects.toThrow();
    });
    expect(server.write.mock.calls.length).toBe(writes);
    expect(h.ctx.recoveryScreen).toBe('reset');
  }, 30_000);

  describe('review findings', () => {
    it('a lock while the new passphrase is being saved never writes a vault of zeroed key bytes', async () => {
      const app = await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      const recoveryKey = await makeKit();
      act(() => h.ctx.lockVault('manual'));
      refreshAuth(app);
      await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });
      const before = JSON.stringify(server.data);

      let saving!: Promise<void>;
      act(() => { saving = h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE); });
      // Locked while Argon2id runs: the held K is zeroed in place.
      act(() => h.ctx.lockVault('sign-out'));
      await act(async () => { await expect(saving).rejects.toThrow(); });

      expect(JSON.stringify(server.data)).toBe(before);
      app.unmount();
      expect(await freshPassphraseUnlock(PASSPHRASE)).toBe(true);
    }, 60_000);

    it('a kit put away while saving never writes a wrap of zeroed bytes', async () => {
      await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      let kit!: PreparedRecoveryKit;
      await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
      const saving = kit.commit();
      kit.discard();
      await act(async () => { await expect(saving).rejects.toThrow(); });
      expect(serverVault().recoveryWrap).toBeUndefined();
    }, 30_000);

    it('does not silently replace a recovery key made on another device', async () => {
      const app = await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      const first = await makeKit();
      // This tab's offer was decided before the other key existed.
      await act(async () => {
        await expect(h.ctx.prepareRecoveryKit()).rejects.toMatchObject({ code: 'exists' });
      });
      // Settings asks to replace, and that works.
      let kit!: PreparedRecoveryKit;
      await act(async () => { kit = await h.ctx.prepareRecoveryKit({ replace: true }); });
      await act(async () => { await kit.commit(); });
      act(() => h.ctx.lockVault('manual'));
      refreshAuth(app);
      let status = '';
      await act(async () => { status = await h.ctx.unlockWithRecoveryKey(first); });
      expect(status).toBe('wrong');
    }, 30_000);

    it('a kit whose stored wrap changed after it was shown is not saved over it', async () => {
      await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      let kit!: PreparedRecoveryKit;
      await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
      // Another device saves a key meanwhile.
      const other = await makeKit(true);
      await act(async () => {
        await expect(kit.commit()).rejects.toMatchObject({ code: 'changed' });
      });
      act(() => h.ctx.lockVault('manual'));
      let status = '';
      await act(async () => { status = await h.ctx.unlockWithRecoveryKey(other); });
      expect(status).toBe('ok');
    }, 30_000);

    it('a failed migration shows no recovery key that could never be saved', async () => {
      server.reset(USER_ID, legacyMetadata);
      server.write.mockImplementationOnce(async () => ({ data: null, error: { message: 'offline', code: '' } }));
      await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      expect(h.ctx.recoveryScreen).toBe('offer');
      await act(async () => {
        await expect(h.ctx.prepareRecoveryKit()).rejects.toMatchObject({ code: 'not-ready' });
      });
    }, 30_000);

    it('a kit write that landed but reported an error is recognised on retry', async () => {
      await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      let kit!: PreparedRecoveryKit;
      await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
      server.write.mockImplementationOnce(async (sent) => {
        server.apply(sent);
        return { data: null, error: { message: 'network error after commit', code: '' } };
      });
      await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'unconfirmed' }); });
      const stored = serverVault().recoveryWrap;
      await act(async () => { await kit.commit(); });
      // Not written twice: the retry saw its own wrap.
      expect(serverVault().recoveryWrap).toEqual(stored);
    }, 30_000);
  
    /** Hold the next read of the row until released: a slow recovery lookup. */
    function slowNextLookup() {
      let release!: () => void;
      const gate = new Promise<void>((resolve) => { release = resolve; });
      server.read.mockImplementationOnce(async (userId) => {
        await gate;
        return server.select(userId);
      });
      return () => release();
    }

    it('a recovery lookup that finishes after a passphrase unlock does not take over the library', async () => {
      const app = await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      const recoveryKey = await makeKit();
      act(() => h.ctx.lockVault('manual'));
      refreshAuth(app);

      const release = slowNextLookup();
      let late!: Promise<string>;
      const reads = server.read.mock.calls.length;
      act(() => { late = h.ctx.unlockWithRecoveryKey(recoveryKey); });
      // The held read is the recovery's, not the one the passphrase unlock makes.
      await waitFor(() => expect(server.read.mock.calls.length).toBe(reads + 1));
      // The writer gives up on the recovery key and unlocks with the passphrase.
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      expect(h.ctx.isUnlocked).toBe(true);

      release();
      await act(async () => { await expect(late).rejects.toThrow(); });
      expect(h.ctx.isUnlocked).toBe(true);
      expect(h.ctx.recoveryScreen).not.toBe('reset');
    }, 30_000);

    it('a recovery lookup that finishes after a manual lock installs no held keys', async () => {
      const app = await openApp();
      await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
      const recoveryKey = await makeKit();
      act(() => h.ctx.lockVault('manual'));
      refreshAuth(app);

      const release = slowNextLookup();
      let late!: Promise<string>;
      act(() => { late = h.ctx.unlockWithRecoveryKey(recoveryKey); });
      act(() => h.ctx.lockVault('manual'));

      release();
      await act(async () => { await expect(late).rejects.toThrow(); });
      expect(h.ctx.recoveryScreen).toBeNull();
      expect(h.ctx.isUnlocked).toBe(false);
    }, 30_000);
  });
});

/** Another device's write lands after this one has read the row and before it writes. */
function otherDeviceWritesFirst(change: (vault: Record<string, unknown>) => Record<string, unknown>) {
  server.write.mockImplementationOnce(async (sent) => {
    server.data = { ...server.data, vault: change(server.data.vault as Record<string, unknown>) };
    return server.apply(sent);
  });
}

describe('two devices write at once (item 136, T2)', () => {
  it('a new recovery key loses to a passphrase change, says so, and saves on the retry without undoing it', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    let kit!: PreparedRecoveryKit;
    await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
    otherDeviceWritesFirst((vault) => ({ ...vault, wrapVersion: 7 }));
    await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'changed' }); });
    expect(serverVault().recoveryWrap).toBeUndefined();
    expect(serverVault().wrapVersion).toBe(7);

    await act(async () => { await kit.commit(); });
    expect(serverVault().recoveryWrap?.recoveryVersion).toBe(1);
    expect(serverVault().wrapVersion).toBe(7);
    app.unmount();
  }, 30_000);

  it('a passphrase reset loses to a new recovery key, and does not undo it', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    act(() => h.ctx.lockVault('manual'));
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    const theirs = { ...serverVault().recoveryWrap, recoveryVersion: 2, wrappedKey: toBase64(new Uint8Array(80).fill(9)) };
    otherDeviceWritesFirst((vault) => ({ ...vault, recoveryWrap: theirs }));
    await act(async () => {
      await expect(h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE)).rejects.toMatchObject({ code: 'changed' });
    });
    expect(serverVault().recoveryWrap).toEqual(theirs);
    expect(h.ctx.isUnlocked).toBe(false);
    app.unmount();
    expect(await freshPassphraseUnlock(PASSPHRASE)).toBe(true);
  }, 60_000);

  it('a passphrase unlock leaves the marker when the setup could not, a wrong passphrase does not', async () => {
    server.account.user_metadata = {};
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase('not the right passphrase 9'); });
    expect(server.updateUser).not.toHaveBeenCalled();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    await waitFor(() => expect(server.account.user_metadata).toEqual(MOVED_METADATA));
    app.unmount();
  }, 30_000);

  it('an earlier attempt that lands late is recognised: the key on screen is the stored one', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    let kit!: PreparedRecoveryKit;
    await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
    const { displayKey } = kit;
    let land!: () => void;
    server.write.mockImplementationOnce(async (sent) => {
      land = () => { server.apply(sent); };
      return { data: null, error: { message: 'timeout', code: '' } };
    });
    await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'unconfirmed' }); });
    server.write.mockImplementationOnce(async (sent) => { land(); return server.apply(sent); });
    await act(async () => { await kit.commit(); });
    act(() => h.ctx.lockVault('manual'));
    let status = '';
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(displayKey); });
    expect(status).toBe('ok');
    app.unmount();
  }, 30_000);

  // #429. The contract: a wrap that reads as damaged or newer is never overwritten.
  const unreadableWraps: Array<[string, Record<string, unknown>]> = [
    ['damaged', { version: 1, recoveryVersion: 4 }],
    ['newer', { version: 2, recoveryVersion: 4 }],
  ];

  it.each(unreadableWraps)('no recovery key is made over a %s recovery wrap, and nothing is written', async (_name, wrap) => {
    server.data = { ...server.data, vault: { ...migratedVault, recoveryWrap: wrap } };
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(h.ctx.recoveryScreen).toBeNull();
    const before = structuredClone(server.data);
    server.write.mockClear();
    for (const replace of [false, true]) {
      await act(async () => {
        await expect(h.ctx.prepareRecoveryKit({ replace })).rejects.toMatchObject({ code: 'unreadable' });
      });
    }
    expect(server.write).not.toHaveBeenCalled();
    expect(server.data).toEqual(before);
    // The passphrase still opens the notes.
    app.unmount();
    expect(await freshPassphraseUnlock(PASSPHRASE)).toBe(true);
  }, 60_000);

  it.each(unreadableWraps)('a wrap that becomes %s while the key is on screen is not written over', async (_name, wrap) => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    let kit!: PreparedRecoveryKit;
    await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
    server.data = { ...server.data, vault: { ...migratedVault, recoveryWrap: wrap } };
    server.write.mockClear();
    await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'unreadable' }); });
    expect(server.write).not.toHaveBeenCalled();
    expect((server.data.vault as VaultMetadata).recoveryWrap).toEqual(wrap);
    kit.discard();
    app.unmount();
  }, 30_000);
});

describe('a write whose answer is lost, then no connection (#470)', () => {
  /** The next write lands, its answer does not come back, and the browser is offline. */
  function loseAnswer() {
    const onLine = vi.spyOn(navigator, 'onLine', 'get');
    server.write.mockImplementationOnce(async (sent) => {
      server.apply(sent);
      onLine.mockReturnValue(false);
      return { data: null, error: { message: 'Failed to fetch', code: '' } };
    });
    return onLine;
  }

  it('a recovery key: never offline, which says nothing changed, until the save is confirmed', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    let kit!: PreparedRecoveryKit;
    await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });

    // Before any write, offline is the truth.
    const onLineBefore = vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false);
    await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'offline' }); });
    onLineBefore.mockRestore();

    const onLine = loseAnswer();
    await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'unconfirmed' }); });
    expect(serverVault().recoveryWrap).toBeDefined();
    // Still offline: this try sends nothing, but the first one landed.
    await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'unconfirmed' }); });

    onLine.mockRestore();
    await act(async () => { await kit.commit(); });
    app.unmount();
  }, 30_000);

  it('a new passphrase after recovery: the same', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    await act(async () => { await h.ctx.unlockWithRecoveryKey(recoveryKey); });

    const onLine = loseAnswer();
    const save = () => h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE);
    await act(async () => { await expect(save()).rejects.toMatchObject({ code: 'unconfirmed' }); });
    await act(async () => { await expect(save()).rejects.toMatchObject({ code: 'unconfirmed' }); });

    onLine.mockRestore();
    await act(async () => { await save(); });
    expect(h.ctx.isUnlocked).toBe(true);
    app.unmount();
  }, 60_000);
});

describe('a cancelled derivation (shell-size plan C1)', () => {
  it('saving a new passphrase after recovery: rethrown as a cancellation, not reported, nothing written', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    let status = '';
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(status).toBe('ok');
    const vaultBefore = JSON.stringify(server.data.vault);
    mockReportReliabilityIssue.mockClear();

    // What a lock mid-derivation makes deriveArgon2id throw.
    vi.mocked(deriveArgon2id).mockRejectedValueOnce(new KdfCancelledError());
    let failure: unknown;
    await act(async () => {
      await h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE).catch((err: unknown) => { failure = err; });
    });
    expect(failure).toBeInstanceOf(KdfCancelledError);
    expect(mockReportReliabilityIssue).not.toHaveBeenCalled();
    expect(JSON.stringify(server.data.vault)).toBe(vaultBefore);
    expect(h.ctx.isUnlocked).toBe(false);
    app.unmount();
  }, 30_000);
});

describe('when the hash-wasm chunk does not load (item 61, step 7)', () => {
  const chunkFailure = () => new KdfLoadError(new TypeError('Failed to fetch dynamically imported module'));

  it('a passphrase unlock throws a retryable error, not a wrong passphrase, and the retry unlocks', async () => {
    const app = await openApp();
    vi.mocked(deriveArgon2id).mockRejectedValueOnce(chunkFailure());
    let failure: unknown;
    await act(async () => {
      await h.ctx.unlockWithPassphrase(PASSPHRASE).then(
        () => { failure = 'resolved'; },
        (err: unknown) => { failure = err; }
      );
    });
    expect(failure).toBeInstanceOf(KdfLoadError);
    expect(h.ctx.isUnlocked).toBe(false);

    let ok = false;
    await act(async () => { ok = await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(ok).toBe(true);
    expect(h.ctx.isUnlocked).toBe(true);
    app.unmount();
  }, 30_000);

  it('saving a new passphrase after a recovery unlock throws, writes nothing, and the retry saves', async () => {
    const app = await openApp();
    await act(async () => { await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    const recoveryKey = await makeKit();
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    let status = '';
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(status).toBe('ok');
    const writesBefore = server.write.mock.calls.length;

    vi.mocked(deriveArgon2id).mockRejectedValueOnce(chunkFailure());
    let failure: unknown;
    await act(async () => {
      await h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE).then(
        () => { failure = 'resolved'; },
        (err: unknown) => { failure = err; }
      );
    });
    // The reset path reports every failure as 'failed', which the reset screen
    // shows as "Try again" (RecoveryPassphraseReset.tsx).
    expect(failure).toMatchObject({ name: 'RecoveryKitError', code: 'failed' });
    expect(server.write.mock.calls.length).toBe(writesBefore);
    expect(h.ctx.recoveryScreen).toBe('reset');
    expect(h.ctx.isUnlocked).toBe(false);

    // When the connection drops during the derivation, the same failure is the
    // offline case, which says nothing changed.
    const onLine = vi.spyOn(navigator, 'onLine', 'get');
    vi.mocked(deriveArgon2id).mockImplementationOnce(async () => {
      onLine.mockReturnValue(false);
      throw chunkFailure();
    });
    await act(async () => {
      await h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE).then(
        () => { failure = 'resolved'; },
        (err: unknown) => { failure = err; }
      );
    });
    onLine.mockRestore();
    expect(failure).toMatchObject({ name: 'RecoveryKitError', code: 'offline' });
    expect(server.write.mock.calls.length).toBe(writesBefore);

    await act(async () => { await h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE); });
    expect(h.ctx.isUnlocked).toBe(true);
    await expectKeysOpenNote(h.ctx.keys);
    app.unmount();
  }, 60_000);
});

describe('minimum client version gate (P2)', () => {
  beforeEach(() => {
    resetClientVersionForTests();
    localStorage.clear();
    sessionStorage.clear();
    mockReportReliabilityIssue.mockReset();
    mockAddBreadcrumb.mockReset();
  });

  it('blocks making a recovery key when outdated, while recovery-key passphrase reset still succeeds', async () => {
    server.reset(USER_ID, { ...legacyMetadata, vault: migratedVault });
    const app = await openApp();
    let unlocked = false;
    await act(async () => { unlocked = await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(unlocked).toBe(true);
    const recoveryKey = await makeKit();

    server.minWebVersion = 2;
    const writesBefore = server.write.mock.calls.length;

    let blockedErr: unknown;
    await act(async () => {
      await h.ctx.prepareRecoveryKit({ replace: true }).then(
        () => { blockedErr = 'resolved'; },
        (err: unknown) => { blockedErr = err; }
      );
    });
    expect(blockedErr).toMatchObject({ name: 'RecoveryKitError', code: 'client-outdated' });
    expect(server.write.mock.calls.length).toBe(writesBefore);
    expect(mockReportReliabilityIssue).not.toHaveBeenCalled();

    // Recovery-key unlock + saving a new passphrase MUST remain allowed so the reader is never locked out.
    act(() => h.ctx.lockVault('manual'));
    refreshAuth(app);
    let unlockStatus = '';
    await act(async () => { unlockStatus = await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(unlockStatus).toBe('ok');

    await act(async () => { await h.ctx.setPassphraseAfterRecovery(NEW_PASSPHRASE); });
    expect(h.ctx.isUnlocked).toBe(true);
    expect(server.write.mock.calls.length).toBe(writesBefore + 1);
    await expectKeysOpenNote(h.ctx.keys);
    app.unmount();
  }, 60_000);

  it('skips background vault migration and key-check upgrade silently when outdated, while unlock still succeeds', async () => {
    server.reset(USER_ID, { ...legacyMetadata });
    server.minWebVersion = 2;
    const { refreshClientVersion } = await import('../services/schemaVersion');
    await refreshClientVersion(USER_ID);

    const app = await openApp();
    let unlocked = false;
    await act(async () => { unlocked = await h.ctx.unlockWithPassphrase(PASSPHRASE); });
    expect(unlocked).toBe(true);
    expect(h.ctx.isUnlocked).toBe(true);
    expect(h.ctx.recoveryScreen).toBeNull();

    // Direct background key-check upgrade also skips silently when outdated.
    const { upgradeLegacyKeyCheck } = await import('../services/vaultUnlock');
    const fakeStore = { read: vi.fn(), write: vi.fn() };
    await upgradeLegacyKeyCheck(fakeStore as never, USER_ID, legacyKeys.encryptionKey, 'test');
    expect(fakeStore.read).not.toHaveBeenCalled();

    await new Promise((r) => setTimeout(r, 50));
    expect(server.write).not.toHaveBeenCalled();
    expect(server.updateUser).not.toHaveBeenCalled();
    expect(mockReportReliabilityIssue).not.toHaveBeenCalled();
    app.unmount();
  }, 60_000);
});
