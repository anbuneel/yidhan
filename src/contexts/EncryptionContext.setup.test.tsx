/**
 * Item 27: account setup, through the real provider with real Web Crypto
 * and real Argon2id. Only Supabase and the auth context are faked, by the in-memory
 * `account_vaults` in `src/test/accountVaultServer.ts`.
 *
 * The last tests drive the real `PassphraseSetup` screen against the same fake server.
 */

import { useEffect } from 'react';
import { describe, it, expect, vi, beforeAll, beforeEach } from 'vitest';
import { render, screen, waitFor, act, fireEvent } from '@testing-library/react';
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

const {
  mockUseAuth,
  mockReportReliabilityIssue,
  mockAddBreadcrumb,
  mockCreateEncryptedNote,
  mockCreateTagOffline,
  mockAddTagToNoteOffline,
} = vi.hoisted(() => ({
  mockUseAuth: vi.fn(),
  mockReportReliabilityIssue: vi.fn(),
  mockAddBreadcrumb: vi.fn(),
  mockCreateEncryptedNote: vi.fn(),
  mockCreateTagOffline: vi.fn(),
  mockAddTagToNoteOffline: vi.fn(),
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

// The real Argon2id, wrapped so a test can make one call fail.
vi.mock('../lib/argon2', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../lib/argon2')>();
  return { ...actual, deriveArgon2id: vi.fn(actual.deriveArgon2id) };
});

vi.mock('../services/encryptedNotes', () => ({
  createEncryptedNote: (...args: unknown[]) => mockCreateEncryptedNote(...args),
}));
vi.mock('../services/offlineTags', () => ({
  createTagOffline: (...args: unknown[]) => mockCreateTagOffline(...args),
}));
vi.mock('../services/offlineNotes', () => ({
  addTagToNoteOffline: (...args: unknown[]) => mockAddTagToNoteOffline(...args),
}));

import { EncryptionProvider, useEncryption } from './EncryptionContext';
import type { AccountSetup, PreparedRecoveryKit } from './EncryptionContext';
import { PassphraseSetup } from '../components/PassphraseSetup';
import { createKeyCheck, deriveKeys, fromBase64, toBase64, verifyKeyCheck } from '../lib/encryption';
import { parseKeyCheckVersion, readVaultMetadata } from '../lib/vaultMetadata';
import type { VaultMetadata } from '../lib/vaultMetadata';
import { generatePassphrase } from '../lib/passphraseGenerator';
import { deriveArgon2id } from '../lib/argon2';
import { MOVED_METADATA } from '../test/accountVaultServer';
import { resetClientVersionForTests } from '../services/schemaVersion';

const USER_ID = '770e8400-e29b-41d4-a716-446655440002';
const OTHER_USER_ID = '880e8400-e29b-41d4-a716-446655440003';

let passphrase: string;
const h = { ctx: null as unknown as ReturnType<typeof useEncryption> };

function Harness() {
  const value = useEncryption();
  useEffect(() => {
    h.ctx = value;
  });
  return null;
}

function tree(withScreen = false) {
  return (
    <EncryptionProvider>
      <Harness />
      {withScreen && <PassphraseSetup />}
    </EncryptionProvider>
  );
}

async function openApp(withScreen = false) {
  mockUseAuth.mockReturnValue({ user: server.user() });
  const app = render(tree(withScreen));
  // The first read has answered: nothing below runs on the boot screen.
  await waitFor(() => expect(h.ctx.vaultStatus).not.toBe('loading'));
  return app;
}

/** Hand the provider the server's current user, as AuthContext does on USER_UPDATED. */
function refreshAuth(app: Awaited<ReturnType<typeof openApp>>, withScreen = false) {
  mockUseAuth.mockReturnValue({ user: server.user() });
  app.rerender(tree(withScreen));
}

function serverVault(): VaultMetadata {
  const read = readVaultMetadata(server.data.vault);
  if (read.status !== 'valid') throw new Error(`vault is ${read.status}`);
  return read.vault;
}

function telemetryText(): string {
  return JSON.stringify([
    mockReportReliabilityIssue.mock.calls.map(([event, err]) => [event, err instanceof Error ? err.message : err]),
    mockAddBreadcrumb.mock.calls,
  ]);
}

async function begin(): Promise<AccountSetup> {
  let setup!: AccountSetup;
  await act(async () => { setup = await h.ctx.beginAccountSetup(passphrase); });
  return setup;
}

async function commit(kit: PreparedRecoveryKit) {
  await act(async () => { await kit.commit(); });
}

beforeEach(() => {
  sessionStorage.clear();
  localStorage.clear();
  server.reset(USER_ID);
  passphrase = generatePassphrase();
  mockReportReliabilityIssue.mockReset();
  mockAddBreadcrumb.mockReset();
  mockCreateEncryptedNote.mockReset();
  mockCreateTagOffline.mockReset();
  mockAddTagToNoteOffline.mockReset();
  mockCreateTagOffline.mockResolvedValue({ id: 'tag-recipes' });
  let noteCount = 0;
  mockCreateEncryptedNote.mockImplementation(async () => ({ id: `starter-${++noteCount}` }));
  mockAddTagToNoteOffline.mockResolvedValue(undefined);
});

describe('account setup (item 27)', () => {
  it('writes nothing until the recovery key is confirmed, then sets the account up in one write', async () => {
    const app = await openApp();
    expect(h.ctx.isEncryptionSetup).toBe(false);
    expect(h.ctx.setupScreen).toBe(false);

    const setup = await begin();
    expect(h.ctx.setupScreen).toBe(true);
    const kit = setup.prepareRecoveryKit();
    expect(server.write).not.toHaveBeenCalled();
    expect(server.data).toEqual({});
    expect(setup.committedKeys()).toBeNull();
    expect(h.ctx.isUnlocked).toBe(false);

    await commit(kit);
    expect(server.write).toHaveBeenCalledTimes(1);

    // Every field in the one write: salt, retired legacy key-check, vault with
    // its key-check and recovery wrap.
    const written = server.write.mock.calls[0][0].data;
    expect(Object.keys(written).sort()).toEqual([
      'encryption_key_check',
      'encryption_key_check_iv',
      'encryption_key_check_version',
      'encryption_salt',
      'encryption_version',
      'vault',
    ]);
    const vault = serverVault();
    expect(vault.wrapVersion).toBe(1);
    expect(vault.keyCheckVersion).toBe(1);
    expect(vault.recoveryWrap?.recoveryVersion).toBe(1);

    // Set up as soon as the row lands, and the setup screen stays up. The keys
    // wait, so the library first loads after the starter notes are written.
    expect(h.ctx.isEncryptionSetup).toBe(true);
    expect(h.ctx.setupScreen).toBe(true);
    expect(h.ctx.setupDone).toBe(true);
    expect(h.ctx.isUnlocked).toBe(false);
    const keys = setup.committedKeys()!;
    expect(await verifyKeyCheck(keys.encryptionKey, vault.keyCheck, vault.keyCheckIv, USER_ID, 2)).toBe(true);

    refreshAuth(app);
    expect(h.ctx.setupScreen).toBe(true);
    expect(h.ctx.isUnlocked).toBe(false);
    act(() => { h.ctx.finishAccountSetup(); });
    expect(h.ctx.setupScreen).toBe(false);
    expect(h.ctx.isUnlocked).toBe(true);
    expect(h.ctx.keys).toBe(keys);
    expect(h.ctx.recoveryScreen).toBeNull();
    app.unmount();

    // Neither secret left the device, in the write or in telemetry.
    const sent = JSON.stringify(server.write.mock.calls);
    expect(sent).not.toContain(passphrase);
    expect(sent).not.toContain(kit.displayKey);
    expect(sent.replace(/-/g, '')).not.toContain(kit.displayKey.replace(/-/g, ''));
    expect(telemetryText()).not.toContain(passphrase);
    expect(telemetryText()).not.toContain(kit.displayKey);
  }, 60_000);

  // Gemini, PR 314: a new account never runs a restore, so nothing settled it and
  // isRestoringKeys stayed true at step 3 and, for good, after a manual lock.
  it('is never restoring keys during or after setup, including after a manual lock', async () => {
    const app = await openApp();
    expect(h.ctx.isRestoringKeys).toBe(false);
    const setup = await begin();
    await commit(setup.prepareRecoveryKit());
    expect(h.ctx.isEncryptionSetup).toBe(true);
    expect(h.ctx.isUnlocked).toBe(false);
    expect(h.ctx.isRestoringKeys).toBe(false);

    refreshAuth(app);
    act(() => { h.ctx.finishAccountSetup(); });
    expect(h.ctx.isUnlocked).toBe(true);

    act(() => { h.ctx.lockVault('manual'); });
    expect(h.ctx.isUnlocked).toBe(false);
    expect(h.ctx.isRestoringKeys).toBe(false);
    app.unmount();
  }, 60_000);

  it('opens on the next sign-in with the passphrase, and with the recovery key, and with nothing else', async () => {
    const first = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    const recoveryKey = kit.displayKey;
    await commit(kit);
    act(() => { h.ctx.finishAccountSetup(); });
    const keysAtSetup = toBase64(h.ctx.keys!.rawEncryptionKey) + toBase64(h.ctx.keys!.rawHashKey);
    first.unmount();

    // A fresh tab: no session to restore. The passphrase opens it, and since a
    // recovery key exists, no offer and no setup follow.
    sessionStorage.clear();
    const second = await openApp();
    expect(h.ctx.isEncryptionSetup).toBe(true);
    expect(h.ctx.setupScreen).toBe(false);
    let ok = false;
    await act(async () => { ok = await h.ctx.unlockWithPassphrase(passphrase); });
    expect(ok).toBe(true);
    expect(toBase64(h.ctx.keys!.rawEncryptionKey) + toBase64(h.ctx.keys!.rawHashKey)).toBe(keysAtSetup);
    expect(h.ctx.recoveryScreen).toBeNull();
    expect(h.ctx.setupScreen).toBe(false);
    second.unmount();

    sessionStorage.clear();
    const third = await openApp();
    let status = '';
    await act(async () => { status = await h.ctx.unlockWithRecoveryKey(recoveryKey); });
    expect(status).toBe('ok');
    expect(h.ctx.recoveryScreen).toBe('reset');
    expect(h.ctx.setupScreen).toBe(false);
    third.unmount();

    // The legacy derivation never produces a random K, and the legacy key-check
    // is a retired one: an old client answers "wrong passphrase", never opens.
    const legacy = await deriveKeys(passphrase, fromBase64(server.data.encryption_salt as string));
    expect(await verifyKeyCheck(
      legacy.encryptionKey,
      server.data.encryption_key_check as string,
      server.data.encryption_key_check_iv as string,
      USER_ID,
      parseKeyCheckVersion(server.data.encryption_key_check_version)!
    )).toBe(false);
    sessionStorage.clear();
    const fourth = await openApp();
    await act(async () => { ok = await h.ctx.unlockWithPassphrase('not the passphrase at all 9'); });
    expect(ok).toBe(false);
    fourth.unmount();
  }, 90_000);

  it('leaves the account untouched when the tab closes before the recovery key is saved', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    expect(kit.displayKey).toBeTruthy();
    app.unmount();
    setup.discard();

    expect(server.write).not.toHaveBeenCalled();
    expect(server.data).toEqual({});
    await expect(kit.commit()).rejects.toMatchObject({ code: 'failed' });
    expect(server.write).not.toHaveBeenCalled();

    // The next sign-in starts setup again from step 1, and it can finish.
    const next = await openApp();
    expect(h.ctx.isEncryptionSetup).toBe(false);
    expect(h.ctx.setupScreen).toBe(false);
    const again = await begin();
    await commit(again.prepareRecoveryKit());
    expect(serverVault().recoveryWrap).toBeDefined();
    next.unmount();
  }, 60_000);

  it('a discarded setup zeroes its key; one discarded after its write keeps the installed keys', async () => {
    const app = await openApp();
    const dropped = await begin();
    const droppedKeys = dropped.committedKeys();
    expect(droppedKeys).toBeNull();
    dropped.discard();
    expect(() => dropped.prepareRecoveryKit()).toThrow();

    const kept = await begin();
    await commit(kept.prepareRecoveryKit());
    const held = kept.committedKeys()!;
    kept.discard();
    expect(held.rawEncryptionKey.some((b) => b !== 0)).toBe(true);
    act(() => { h.ctx.finishAccountSetup(); });
    expect(h.ctx.keys).toBe(held);
    expect(h.ctx.isUnlocked).toBe(true);
    app.unmount();
  }, 60_000);

  it('never overwrites an account set up in another tab meanwhile', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();

    // Another tab finished first.
    const elsewhere = await deriveKeys('another tab passphrase 7');
    const check = await createKeyCheck(elsewhere.encryptionKey, USER_ID);
    server.data = {
      encryption_salt: toBase64(elsewhere.salt),
      encryption_key_check: check.keyCheck,
      encryption_key_check_iv: check.keyCheckIv,
      encryption_key_check_version: check.keyCheckVersion,
    };
    const before = structuredClone(server.data);

    let caught: unknown;
    await act(async () => { await kit.commit().catch((err: unknown) => { caught = err; }); });
    expect(caught).toMatchObject({ code: 'changed' });
    expect(server.write).not.toHaveBeenCalled();
    expect(server.data).toEqual(before);
    expect(h.ctx.isUnlocked).toBe(false);
    app.unmount();
  }, 60_000);

  it('a write that landed but reported an error is recognised on retry, not written twice', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    server.write.mockImplementationOnce(async (sent) => {
      server.apply(sent);
      return { data: null, error: { message: 'gateway timeout', code: '' } };
    });

    let caught: unknown;
    await act(async () => { await kit.commit().catch((err: unknown) => { caught = err; }); });
    expect(caught).toMatchObject({ code: 'failed' });
    expect(setup.committedKeys()).toBeNull();

    await commit(kit);
    expect(server.write).toHaveBeenCalledTimes(1);
    expect(setup.committedKeys()).not.toBeNull();
    expect(h.ctx.setupScreen).toBe(true);
    app.unmount();
  }, 60_000);

  it('leaves the marker for old clients, only after the row is stored', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    expect(server.updateUser).not.toHaveBeenCalled();
    await commit(kit);
    await waitFor(() => expect(server.account.user_metadata).toEqual(MOVED_METADATA));
    expect(server.write.mock.invocationCallOrder[0]).toBeLessThan(server.updateUser.mock.invocationCallOrder[0]);
    app.unmount();
  }, 60_000);

  it('a marker that does not land changes nothing about the setup, and is reported', async () => {
    server.updateUser.mockRejectedValue(new TypeError('Failed to fetch'));
    const app = await openApp();
    const setup = await begin();
    await commit(setup.prepareRecoveryKit());
    expect(setup.committedKeys()).not.toBeNull();
    await waitFor(() => expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
      expect.objectContaining({ message: 'Could not mark user_metadata as moved' }), expect.any(Error)
    ));
    app.unmount();
  }, 60_000);

  it('a write that went to another account is not taken for this one', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    server.write.mockImplementationOnce(async (sent) => {
      // Another tab signed in to a second account after the check.
      server.account.id = OTHER_USER_ID;
      return server.apply(sent);
    });
    await act(async () => { await expect(kit.commit()).rejects.toMatchObject({ code: 'changed' }); });
    expect(setup.committedKeys()).toBeNull();
    expect(localStorage.getItem(`yidhan-${USER_ID}-vault-copy`)).toBeNull();
    expect(server.updateUser).not.toHaveBeenCalled();
    app.unmount();
  }, 60_000);

  it('a Continue that failed does not hold the setup screen once the account is set up elsewhere', async () => {
    const app = await openApp();
    vi.mocked(deriveArgon2id).mockRejectedValueOnce(new Error('no chunk'));
    await act(async () => { await expect(h.ctx.beginAccountSetup(passphrase)).rejects.toThrow(); });
    expect(h.ctx.setupScreen).toBe(false);
    app.unmount();
  }, 60_000);

  it('never sets up over a key that is only in user_metadata', async () => {
    // An old client set this account up after migration A, so the table has no row.
    server.account.user_metadata = { encryption_salt: 'c2FsdA==', vault: { version: 1 } };
    mockUseAuth.mockReturnValue({ user: { ...server.user(), user_metadata: {} } });
    const app = render(tree());
    await waitFor(() => expect(h.ctx.vaultStatus).toBe('unavailable'));
    await expect(h.ctx.beginAccountSetup(passphrase)).rejects.toThrow(/Could not reach your account/);
    expect(server.write).not.toHaveBeenCalled();
    app.unmount();
  });

  it('enforces the strength policy in the context, not only on the screen', async () => {
    const app = await openApp();
    await expect(h.ctx.beginAccountSetup('short')).rejects.toThrow(/at least 12/);
    await expect(h.ctx.beginAccountSetup('alllowercaseletters')).rejects.toThrow(/stronger/);
    expect(h.ctx.setupScreen).toBe(false);
    app.unmount();
  });

  it('an existing account never enters the setup, whether it unlocks or restores', async () => {
    const existingKeys = await deriveKeys('an existing writer passphrase 5');
    const check = await createKeyCheck(existingKeys.encryptionKey, USER_ID);
    server.data = {
      encryption_salt: toBase64(existingKeys.salt),
      encryption_key_check: check.keyCheck,
      encryption_key_check_iv: check.keyCheckIv,
      encryption_key_check_version: check.keyCheckVersion,
    };
    const app = await openApp();
    expect(h.ctx.isEncryptionSetup).toBe(true);
    expect(h.ctx.setupScreen).toBe(false);
    await expect(h.ctx.beginAccountSetup(passphrase)).rejects.toThrow(/already set up/);
    expect(h.ctx.setupScreen).toBe(false);

    await act(async () => { await h.ctx.unlockWithPassphrase('an existing writer passphrase 5'); });
    expect(h.ctx.isUnlocked).toBe(true);
    expect(h.ctx.setupScreen).toBe(false);
    app.unmount();

    // A refresh restores from sessionStorage: still no setup.
    const restored = await openApp();
    // The first unlock started a migration. jsdom has no Worker, so its Argon2id run holds
    // the main thread for about as long as waitFor's default.
    await waitFor(() => expect(h.ctx.isUnlocked).toBe(true), { timeout: 20_000 });
    expect(h.ctx.setupScreen).toBe(false);
    restored.unmount();
  }, 60_000);

  it('still counts as set up after step 3, with no help from the auth context', async () => {
    const app = await openApp();
    const setup = await begin();
    await commit(setup.prepareRecoveryKit());
    // No refreshAuth: the auth context knows nothing about the row.
    act(() => { h.ctx.finishAccountSetup(); });
    expect(h.ctx.setupScreen).toBe(false);
    expect(h.ctx.isEncryptionSetup).toBe(true);
    expect(h.ctx.isUnlocked).toBe(true);
    await expect(h.ctx.beginAccountSetup(generatePassphrase())).rejects.toThrow(/already set up/);
    app.unmount();
  }, 60_000);

  it('a lock while the write is in flight holds nothing afterwards', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    server.write.mockImplementationOnce(async (sent) => {
      await gate;
      return server.apply(sent);
    });

    let pending!: Promise<void>;
    act(() => { pending = kit.commit(); });
    await waitFor(() => expect(server.write).toHaveBeenCalledTimes(1));
    act(() => { h.ctx.lockVault('sign-out'); });
    await act(async () => { release(); await pending; });

    // The write landed, so the account is set up on the server, but this tab
    // keeps nothing: no session copy, no keys for the starter notes, no step 3.
    expect(serverVault().recoveryWrap).toBeDefined();
    expect(sessionStorage.length).toBe(0);
    expect(setup.committedKeys()).toBeNull();
    expect(h.ctx.setupScreen).toBe(false);
    expect(h.ctx.setupDone).toBe(false);
    expect(h.ctx.isUnlocked).toBe(false);
    app.unmount();
  }, 60_000);

  it('a setup that sent its write cannot make a second recovery key', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    server.write.mockImplementationOnce(async () => ({ data: null, error: { message: 'gateway timeout', code: '' } }));
    await act(async () => { await kit.commit().catch(() => undefined); });
    expect(setup.writeAttempted()).toBe(true);
    expect(() => setup.prepareRecoveryKit()).toThrow();
    app.unmount();
  }, 60_000);

  it('a sign-out between the write and step 3 ends the setup screen', async () => {
    const app = await openApp();
    const setup = await begin();
    await commit(setup.prepareRecoveryKit());
    const held = setup.committedKeys()!;
    expect(sessionStorage.length).toBe(1);
    expect(h.ctx.setupScreen).toBe(true);
    act(() => { h.ctx.lockVault('sign-out'); });
    expect(h.ctx.setupScreen).toBe(false);
    expect(h.ctx.isUnlocked).toBe(false);
    // The held keys are zeroed and the session copy cleared.
    expect(held.rawEncryptionKey.every((b) => b === 0)).toBe(true);
    expect(sessionStorage.length).toBe(0);
    // Leaving step 3 afterwards installs nothing.
    act(() => { h.ctx.finishAccountSetup(); });
    expect(h.ctx.isUnlocked).toBe(false);
    app.unmount();
  }, 60_000);

  it('a different account signing in before the write never receives the keys', async () => {
    const app = await openApp();
    const setup = await begin();
    const kit = setup.prepareRecoveryKit();
    server.account.id = OTHER_USER_ID;
    refreshAuth(app);
    expect(h.ctx.setupScreen).toBe(false);

    let caught: unknown;
    await act(async () => { await kit.commit().catch((err: unknown) => { caught = err; }); });
    expect(caught).toMatchObject({ code: 'changed' });
    expect(server.write).not.toHaveBeenCalled();
    expect(h.ctx.isUnlocked).toBe(false);
    app.unmount();
  }, 60_000);

  describe('leaving the setup screen and coming back (the account gate, simplified)', () => {
    /** What the gate shows: the setup while it is open or the account is unset, else the unlock screen. */
    function Gate({ show }: { show: boolean }) {
      const { isEncryptionSetup, setupScreen } = useEncryption();
      if (!show) return <p>public page</p>;
      return !isEncryptionSetup || setupScreen ? <PassphraseSetup /> : <p>unlock screen</p>;
    }
    function gateTree(show: boolean) {
      return (
        <EncryptionProvider>
          <Harness />
          <Gate show={show} />
        </EncryptionProvider>
      );
    }
    function renderGate(show: boolean, app?: ReturnType<typeof render>) {
      mockUseAuth.mockReturnValue({ user: server.user() });
      if (app) {
        app.rerender(gateTree(show));
        return app;
      }
      return render(gateTree(show));
    }
    async function openGate() {
      const app = renderGate(true);
      await waitFor(() => expect(h.ctx.vaultStatus).not.toBe('loading'));
      return app;
    }

    const OWN = 'a quiet harbour 42';
    function chooseOwn() {
      const own = screen.queryByRole('button', { name: 'Type my own instead' });
      if (own) fireEvent.click(own);
      fireEvent.change(screen.getByLabelText('Passphrase'), { target: { value: OWN } });
      fireEvent.change(screen.getByLabelText('Confirm passphrase'), { target: { value: OWN } });
      fireEvent.click(screen.getByRole('button', { name: 'Continue' }));
    }
    async function reachSave() {
      chooseOwn();
      const key = (await screen.findByTestId('recovery-key', {}, { timeout: 20_000 })).textContent!;
      fireEvent.click(screen.getByRole('button', { name: /saved it/ }));
      fireEvent.change(screen.getByLabelText('Recovery key'), { target: { value: key } });
      fireEvent.click(screen.getByRole('button', { name: 'Save recovery key' }));
    }

    it('a write that lands after the screen was left leads to the unlock screen, not a dead step 1', async () => {
      const app = await openGate();
      let release!: () => void;
      const held = new Promise<void>((resolve) => { release = resolve; });
      server.write.mockImplementationOnce(async (sent) => {
        await held;
        return server.apply(sent);
      });
      await reachSave();
      await waitFor(() => expect(server.write).toHaveBeenCalledTimes(1));

      // The writer goes to a public page while the write is in flight.
      renderGate(false, app);
      await act(async () => { release(); await Promise.resolve(); });
      await waitFor(() => expect(serverVault().recoveryWrap).toBeDefined());
      await act(async () => { await new Promise((r) => setTimeout(r, 0)); });

      // Back to the app, which knows about the row by now.
      renderGate(true, app);
      expect(await screen.findByText('unlock screen')).toBeInTheDocument();
      expect(screen.queryByText('Step 1 of 2')).toBeNull();
      app.unmount();
    }, 60_000);

    it('a remount after the write landed goes on to the library, not step 1', async () => {
      const app = await openGate();
      // The starter notes never finish, so the screen is still up when it is left.
      mockCreateEncryptedNote.mockImplementation(() => new Promise(() => {}));
      await reachSave();
      await waitFor(() => expect(h.ctx.setupDone).toBe(true), { timeout: 20_000 });
      expect(h.ctx.isUnlocked).toBe(false);
      renderGate(false, app);
      renderGate(true, app);
      await waitFor(() => expect(h.ctx.isUnlocked).toBe(true));
      expect(screen.getByText('unlock screen')).toBeInTheDocument();
      app.unmount();
    }, 60_000);

    it('leaving before Save, then coming back, starts again at step 1 and can finish', async () => {
      const app = await openGate();
      chooseOwn();
      await screen.findByTestId('recovery-key', {}, { timeout: 20_000 });
      renderGate(false, app);
      renderGate(true, app);
      expect(screen.getByText('Step 1 of 2')).toBeInTheDocument();
      expect(server.write).not.toHaveBeenCalled();
      await reachSave();
      await waitFor(() => expect(h.ctx.isUnlocked).toBe(true), { timeout: 20_000 });
      app.unmount();
    }, 60_000);
  });

  describe('with no recovery key', () => {
    async function beginSuggested(): Promise<AccountSetup> {
      let setup!: AccountSetup;
      await act(async () => { setup = await h.ctx.beginAccountSetup(passphrase, { suggested: true }); });
      return setup;
    }
    const gatewayTimeout = { data: null, error: { message: 'gateway timeout', code: '' } };

    it('is refused for a passphrase the writer chose, whatever the caller claims', async () => {
      const app = await openApp();
      const own = await begin();
      await act(async () => {
        await expect(own.commitWithoutRecoveryKey()).rejects.toMatchObject({ code: 'failed' });
      });
      own.discard();
      await act(async () => {
        await expect(h.ctx.beginAccountSetup('a quiet harbour 42', { suggested: true })).rejects.toThrow(/Not a passphrase/);
      });
      expect(server.write).not.toHaveBeenCalled();
      expect(h.ctx.setupScreen).toBe(false);
      app.unmount();
    }, 60_000);

    it('a put-away setup writes nothing', async () => {
      const app = await openApp();
      const setup = await beginSuggested();
      setup.discard();
      await act(async () => {
        await expect(setup.commitWithoutRecoveryKey()).rejects.toMatchObject({ code: 'failed' });
      });
      expect(server.write).not.toHaveBeenCalled();
      app.unmount();
    }, 60_000);

    it('makes no recovery key once it has started, which could never be saved', async () => {
      const app = await openApp();
      const setup = await beginSuggested();
      await act(async () => {
        const saving = setup.commitWithoutRecoveryKey();
        expect(() => setup.prepareRecoveryKit()).toThrow();
        await saving;
      });
      expect(server.write).toHaveBeenCalledTimes(1);
      app.unmount();
    }, 60_000);

    it('never overwrites an account set up in another tab meanwhile', async () => {
      const app = await openApp();
      const setup = await beginSuggested();
      server.data = { encryption_salt: 'c2FsdHNhbHRzYWx0c2FsdA==' };
      const before = structuredClone(server.data);
      await act(async () => {
        await expect(setup.commitWithoutRecoveryKey()).rejects.toMatchObject({ code: 'changed' });
      });
      expect(server.write).not.toHaveBeenCalled();
      expect(server.data).toEqual(before);
      app.unmount();
    }, 60_000);

    it('a write that landed but reported an error is recognised, also once another device added a recovery key', async () => {
      const app = await openApp();
      const setup = await beginSuggested();
      server.write.mockImplementationOnce(async (sent) => {
        server.apply(sent);
        return gatewayTimeout;
      });
      await act(async () => {
        await expect(setup.commitWithoutRecoveryKey()).rejects.toMatchObject({ code: 'failed' });
      });
      expect(setup.writeAttempted()).toBe(true);
      expect(() => setup.prepareRecoveryKit()).toThrow();
      const recoveryWrap = { version: 1, recoveryVersion: 1, wrappedKey: 'd3JhcA==', wrapIv: 'aXY=', createdAt: 'now' };
      server.data = { ...server.data, vault: { ...(server.data.vault as object), recoveryWrap } };

      await act(async () => { await setup.commitWithoutRecoveryKey(); });
      expect(server.write).toHaveBeenCalledTimes(1);
      expect((server.data.vault as VaultMetadata).recoveryWrap).toEqual(recoveryWrap);
      expect(setup.committedKeys()).not.toBeNull();
      app.unmount();
    }, 60_000);

    it('after a recovery key was sent, only that key can finish the setup', async () => {
      const app = await openApp();
      const setup = await beginSuggested();
      const kit = setup.prepareRecoveryKit();
      server.write.mockImplementationOnce(async () => gatewayTimeout);
      await act(async () => { await kit.commit().catch(() => undefined); });
      await act(async () => {
        await expect(setup.commitWithoutRecoveryKey()).rejects.toMatchObject({ code: 'failed' });
      });
      await commit(kit);
      expect(serverVault().recoveryWrap).toBeDefined();
      app.unmount();
    }, 60_000);

    it('a lock while the write is in flight holds nothing afterwards', async () => {
      const app = await openApp();
      const setup = await beginSuggested();
      let release!: () => void;
      const gate = new Promise<void>((resolve) => { release = resolve; });
      server.write.mockImplementationOnce(async (sent) => {
        await gate;
        return server.apply(sent);
      });
      let pending!: Promise<void>;
      act(() => { pending = setup.commitWithoutRecoveryKey(); });
      await waitFor(() => expect(server.write).toHaveBeenCalledTimes(1));
      act(() => { h.ctx.lockVault('sign-out'); });
      await act(async () => { release(); await pending; });
      expect(sessionStorage.length).toBe(0);
      expect(setup.committedKeys()).toBeNull();
      expect(h.ctx.setupScreen).toBe(false);
      app.unmount();
    }, 60_000);

    it('a recovery key made later opens the account and sets a new passphrase', async () => {
      const app = await openApp();
      const setup = await beginSuggested();
      await act(async () => { await setup.commitWithoutRecoveryKey(); });
      act(() => { h.ctx.finishAccountSetup(); });
      // The library opens with no recovery screen over it.
      expect(h.ctx.recoveryScreen).toBeNull();
      let kit!: PreparedRecoveryKit;
      await act(async () => { kit = await h.ctx.prepareRecoveryKit(); });
      const key = kit.displayKey;
      await commit(kit);
      expect(serverVault().recoveryWrap?.recoveryVersion).toBe(1);
      act(() => { h.ctx.lockVault('manual'); });
      let status = '';
      await act(async () => { status = await h.ctx.unlockWithRecoveryKey(key); });
      expect(status).toBe('ok');
      await act(async () => { await h.ctx.setPassphraseAfterRecovery('another harbour entirely 7'); });
      expect(h.ctx.isUnlocked).toBe(true);
      app.unmount();
    }, 90_000);
  });

  it('the screen: suggested passphrase, two words typed back, one write with no recovery wrap, and the library', async () => {
    const app = await openApp(true);
    const suggested = screen.getByTestId('suggested-passphrase').textContent!;
    const words = suggested.split('-');
    fireEvent.click(screen.getByRole('button', { name: 'Continue' }));
    const fields = await screen.findAllByLabelText(/^Word [1-6]$/, {}, { timeout: 20_000 });
    expect(server.write).not.toHaveBeenCalled();
    const asked = screen.getAllByText(/^Word [1-6]$/).map((label) => Number(label.textContent!.slice(5)) - 1);
    fields.forEach((field, i) => fireEvent.change(field, { target: { value: words[asked[i]] } }));
    fireEvent.click(screen.getByRole('button', { name: 'Open my notes' }));

    await waitFor(() => expect(h.ctx.isUnlocked).toBe(true), { timeout: 20_000 });
    expect(h.ctx.setupScreen).toBe(false);
    expect(h.ctx.recoveryScreen).toBeNull();
    expect(server.write).toHaveBeenCalledTimes(1);
    const sentVault = server.write.mock.calls[0][0].data.vault as Record<string, unknown>;
    expect(JSON.parse(JSON.stringify(sentVault))).not.toHaveProperty('recoveryWrap');
    // The starter notes were written first, with the keys the library now holds.
    expect(mockCreateEncryptedNote).toHaveBeenCalledTimes(2);
    expect(mockCreateEncryptedNote.mock.calls[0][3]).toBe(h.ctx.keys);

    // The suggested passphrase opens it again, and no offer follows.
    app.unmount();
    sessionStorage.clear();
    const next = await openApp();
    let ok = false;
    await act(async () => { ok = await h.ctx.unlockWithPassphrase(suggested); });
    expect(ok).toBe(true);
    expect(h.ctx.recoveryScreen).toBeNull();
    next.unmount();
    expect(JSON.stringify(server.write.mock.calls)).not.toContain(suggested);
    expect(telemetryText()).not.toContain(suggested);
  }, 120_000);

  it('blocks first-time account setup when client is outdated before or during setup', async () => {
    resetClientVersionForTests();
    server.minWebVersion = 2;
    const app = await openApp();

    let blockedErr: unknown;
    await act(async () => {
      await h.ctx.beginAccountSetup(passphrase).then(
        () => { blockedErr = 'resolved'; },
        (err: unknown) => { blockedErr = err; }
      );
    });
    expect(blockedErr).toMatchObject({ name: 'RecoveryKitError', code: 'client-outdated' });
    expect(server.write).not.toHaveBeenCalled();
    expect(mockReportReliabilityIssue).not.toHaveBeenCalled();

    // Now allow step 1, then raise the floor before commit in step 2.
    server.minWebVersion = 1;
    const setup = await begin();
    let kit!: PreparedRecoveryKit;
    await act(async () => { kit = await setup.prepareRecoveryKit(); });

    server.minWebVersion = 2;
    let commitErr: unknown;
    await act(async () => {
      await kit.commit().then(
        () => { commitErr = 'resolved'; },
        (err: unknown) => { commitErr = err; }
      );
    });
    expect(commitErr).toMatchObject({ name: 'RecoveryKitError', code: 'client-outdated' });
    expect(server.write).not.toHaveBeenCalled();
    app.unmount();
  }, 60_000);
});
