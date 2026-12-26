import { useState } from 'react';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor, fireEvent, act } from '@testing-library/react';
import { EncryptionProvider, useEncryption } from './EncryptionContext';

const {
  mockUseAuth,
  mockCreateKeyCheck,
  mockImportSessionKeys,
  mockExportSessionKeys,
  mockVerifyKeyCheck,
  mockReportReliabilityIssue,
  mockAddReliabilityBreadcrumb,
  mockDeriveKeys,
  mockBuildMigratedVault,
  mockUnlockVault,
} = vi.hoisted(() => ({
  mockDeriveKeys: vi.fn(),
  mockBuildMigratedVault: vi.fn(),
  mockUnlockVault: vi.fn(),
  mockUseAuth: vi.fn(),
  mockCreateKeyCheck: vi.fn(),
  mockImportSessionKeys: vi.fn(),
  mockExportSessionKeys: vi.fn(),
  mockVerifyKeyCheck: vi.fn(),
  mockReportReliabilityIssue: vi.fn(),
  mockAddReliabilityBreadcrumb: vi.fn(),
}));

const { server } = await vi.hoisted(async () => {
  const { createVaultServer } = await import('../test/accountVaultServer');
  return { server: createVaultServer() };
});

vi.mock('./AuthContext', () => ({
  useAuth: () => mockUseAuth(),
}));

vi.mock('../lib/supabase', () => ({ supabase: server.client }));

vi.mock('../lib/encryption', () => ({
  deriveKeys: mockDeriveKeys,
  createKeyCheck: mockCreateKeyCheck,
  verifyKeyCheck: mockVerifyKeyCheck,
  exportSessionKeys: mockExportSessionKeys,
  importSessionKeys: mockImportSessionKeys,
  toBase64: vi.fn(),
  fromBase64: vi.fn(),
  KEY_CHECK_VERSION: 2,
  ARGON2_PARAMS: { parallelism: 1, iterations: 3, memorySize: 65536, hashLength: 64 },
}));

// The metadata reader and copyMasterKey are pure and run for real; the two
// Argon2id-backed operations are mocked.
vi.mock('../lib/vaultKey', async (importOriginal) => ({
  ...(await importOriginal<typeof import('../lib/vaultKey')>()),
  buildMigratedVault: mockBuildMigratedVault,
  unlockVault: mockUnlockVault,
}));

vi.mock('../utils/reliabilityTelemetry', () => ({
  addReliabilityBreadcrumb: mockAddReliabilityBreadcrumb,
  reportReliabilityIssue: mockReportReliabilityIssue,
}));

function Probe() {
  const { isUnlocked } = useEncryption();
  return <div>{isUnlocked ? 'unlocked' : 'locked'}</div>;
}

function ControlsProbe() {
  const { isUnlocked, lockVault } = useEncryption();

  return (
    <div>
      <div>{isUnlocked ? 'unlocked' : 'locked'}</div>
      <button type="button" onClick={() => lockVault('auto-lock')}>Auto lock</button>
      <button type="button" onClick={() => lockVault('manual')}>Manual lock</button>
      <button type="button" onClick={() => lockVault('sign-out')}>Sign out</button>
    </div>
  );
}

function UnlockProbe() {
  const { unlockWithPassphrase } = useEncryption();
  const [result, setResult] = useState('idle');

  return (
    <div>
      <div>{result}</div>
      <button
        type="button"
        onClick={async () => {
          try {
            const success = await unlockWithPassphrase('correct-passphrase');
            setResult(success ? 'success' : 'incorrect');
          } catch (err) {
            setResult(err instanceof Error ? `error:${err.message}` : 'error');
          }
        }}
      >
        Unlock
      </button>
    </div>
  );
}

function createFakeKeys() {
  return {
    encryptionKey: {} as CryptoKey,
    hashKey: {} as CryptoKey,
    salt: new Uint8Array([1, 2, 3]),
    rawEncryptionKey: new Uint8Array(32),
    rawHashKey: new Uint8Array(32),
  };
}

const b64 = (n: number) => btoa(String.fromCharCode(...new Uint8Array(n).fill(1)));
const validVault = {
  version: 1,
  wrapVersion: 1,
  kekSalt: b64(16),
  wrappedKey: b64(80),
  wrapIv: b64(12),
  keyCheck: b64(35),
  keyCheckIv: b64(12),
  keyCheckVersion: 1,
  migratedAt: '2026-11-07T00:00:00.000Z',
};

const USER_ID = 'vault-user-1';
const baseData = {
  encryption_salt: 'c2FsdA==',
  encryption_key_check: 'key-check',
  encryption_key_check_iv: 'key-check-iv',
  encryption_key_check_version: 2,
};

/** Sign in to an account whose row holds `data`, with this device's copy of it. */
function signIn(data: Record<string, unknown>) {
  server.reset(USER_ID, data);
  localStorage.setItem(`yidhan-${USER_ID}-vault-copy`, JSON.stringify({ data, revision: 1 }));
  mockUseAuth.mockReturnValue({ user: server.user() });
}

beforeEach(() => {
  sessionStorage.clear();
  localStorage.clear();
  signIn(baseData);
  mockCreateKeyCheck.mockReset();
  mockImportSessionKeys.mockReset();
  mockExportSessionKeys.mockReset();
  mockVerifyKeyCheck.mockReset();
  mockReportReliabilityIssue.mockReset();
  mockAddReliabilityBreadcrumb.mockReset();
  mockDeriveKeys.mockReset();
  mockBuildMigratedVault.mockReset();
  mockUnlockVault.mockReset();
  mockBuildMigratedVault.mockResolvedValue(validVault);
  mockCreateKeyCheck.mockResolvedValue({
    keyCheck: 'key-check-v2',
    keyCheckIv: 'key-check-iv-v2',
    keyCheckVersion: 2,
  });
  mockExportSessionKeys.mockReturnValue({
    version: 2,
    encKey: 'enc',
    hashKey: 'hash',
    salt: 'salt',
    checksum: 'deadbeef',
  });
});

async function settle() {
  await act(async () => { await new Promise((r) => setTimeout(r, 0)); });
}

describe('EncryptionContext telemetry', () => {
  it('verifies session restore before unlocking', async () => {
    const fakeKeys = createFakeKeys();

    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(mockVerifyKeyCheck).toHaveBeenCalledWith(
        fakeKeys.encryptionKey,
        'key-check',
        'key-check-iv',
        'vault-user-1',
        2
      );
    });

    expect(screen.getByText('unlocked')).toBeInTheDocument();
    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBe(
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'deadbeef' })
    );
  });

  it('does not recreate remembered keys from a session-only restore after another tab cleared them', async () => {
    const fakeKeys = createFakeKeys();

    localStorage.setItem('yidhan-vault-user-1-vault-remember-browser', 'true');
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBe(
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'deadbeef' })
    );
    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).toBeNull();
  });

  it('refreshes an existing remembered blob after a successful session restore', async () => {
    const fakeKeys = createFakeKeys();

    localStorage.setItem('yidhan-vault-user-1-vault-remember-browser', 'true');
    localStorage.setItem(
      'yidhan-vault-user-1-vault-persisted-keys',
      JSON.stringify({ version: 1, encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ version: 1, encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).toBe(
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'deadbeef' })
    );
  });

  it('upgrades legacy key-check metadata after a successful restore', async () => {
    const fakeKeys = createFakeKeys();

    signIn({
      encryption_salt: 'c2FsdA==',
      encryption_key_check: 'key-check',
      encryption_key_check_iv: 'key-check-iv',
    });
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    expect(mockVerifyKeyCheck).toHaveBeenCalledWith(
      fakeKeys.encryptionKey,
      'key-check',
      'key-check-iv',
      'vault-user-1',
      1
    );
    await waitFor(() => {
      expect(server.data).toEqual({
        encryption_salt: 'c2FsdA==',
        encryption_key_check: 'key-check-v2',
        encryption_key_check_iv: 'key-check-iv-v2',
        encryption_key_check_version: 2,
      });
    });
  });

  describe('the legacy key-check upgrade against another device (W3)', () => {
    const oldFormat = {
      encryption_salt: 'c2FsdA==',
      encryption_key_check: 'key-check',
      encryption_key_check_iv: 'key-check-iv',
    };
    // A new passphrase set elsewhere: a new wrap, and a retired check so the old
    // passphrase stops opening the account. Writing the old check back would undo that.
    const newPassphrase = {
      ...oldFormat,
      encryption_key_check: 'retired',
      encryption_key_check_iv: 'retired-iv',
      encryption_key_check_version: 2,
      vault: { ...validVault, wrapVersion: 2, keyCheckVersion: 2 },
    };

    async function unlockFromOldSession() {
      sessionStorage.setItem(
        'yidhan-vault-user-1-vault-session',
        JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
      );
      mockImportSessionKeys.mockResolvedValue(createFakeKeys());
      mockVerifyKeyCheck.mockResolvedValue(true);
      render(<EncryptionProvider><Probe /></EncryptionProvider>);
      await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    }

    it('a change that lands between its read and its write is kept: the revision refuses it', async () => {
      signIn(oldFormat);
      server.write.mockImplementationOnce(async (sent) => {
        server.data = newPassphrase;
        return server.apply(sent);
      });
      await unlockFromOldSession();
      await waitFor(() => expect(server.write).toHaveBeenCalled());
      await settle();
      // Sent once, refused, and not sent again.
      expect(server.write).toHaveBeenCalledTimes(1);
      expect(server.write.mock.calls[0][0]).toMatchObject({ kind: 'update', expected: 1, revision: 2 });
      expect(server.data).toEqual(newPassphrase);
    });

    it('a change that lands before its read is seen, and nothing is written', async () => {
      signIn(oldFormat);
      let reads = 0;
      server.read.mockImplementation(async (userId) => {
        // The first read opens the account. Every later one follows the other device.
        if (reads++ === 1) server.data = newPassphrase;
        return server.select(userId);
      });
      await unlockFromOldSession();
      await waitFor(() => expect(reads).toBeGreaterThan(1));
      await settle();
      expect(server.write).not.toHaveBeenCalled();
      expect(server.data).toEqual(newPassphrase);
    });

    it('a vault that is already stored travels with the upgrade', async () => {
      const vault = { version: 2, from: 'a newer app' };
      signIn({ ...oldFormat, vault });
      await unlockFromOldSession();
      await waitFor(() => expect(server.data.encryption_key_check).toBe('key-check-v2'));
      expect(server.data.vault).toEqual(vault);
    });
  });

  it('clears session restore blobs that fail key-check and stays locked', async () => {
    const fakeKeys = createFakeKeys();

    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(false);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
        expect.objectContaining({
          category: 'vault',
          message: 'Vault session keys failed key-check',
        })
      );
    });

    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBeNull();
    expect(screen.getByText('locked')).toBeInTheDocument();
  });

  it('fails closed when session restore cannot be verified', async () => {
    const fakeKeys = createFakeKeys();

    signIn({
      encryption_salt: 'c2FsdA==',
    });
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
        expect.objectContaining({
          category: 'vault',
          message: 'Vault session restore missing key-check metadata',
        })
      );
    });

    expect(mockVerifyKeyCheck).not.toHaveBeenCalled();
    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBeNull();
    expect(screen.getByText('locked')).toBeInTheDocument();
  });

  it('reports corrupted session restore blobs and clears session storage', async () => {
    sessionStorage.setItem('yidhan-vault-user-1-vault-session', '{bad-json');

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
        expect.objectContaining({
          category: 'vault',
          message: 'Vault session restore failed',
        }),
        expect.anything()
      );
    });

    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBeNull();
    expect(screen.getByText('locked')).toBeInTheDocument();
  });

  it('reports checksum failures during session restore and clears session storage', async () => {
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'bad' })
    );
    mockImportSessionKeys.mockRejectedValue(new Error('Session blob integrity check failed'));

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
        expect.objectContaining({
          category: 'vault',
          message: 'Vault session restore failed',
        }),
        expect.anything()
      );
    });

    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBeNull();
    expect(screen.getByText('locked')).toBeInTheDocument();
  });

  it('reports remembered-browser key-check failures and clears persisted keys', async () => {
    const fakeKeys = createFakeKeys();

    localStorage.setItem('yidhan-vault-user-1-vault-remember-browser', 'true');
    localStorage.setItem(
      'yidhan-vault-user-1-vault-persisted-keys',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(false);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(mockVerifyKeyCheck).toHaveBeenCalled();
    });

    expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
      expect.objectContaining({
        category: 'vault',
        message: 'Persisted vault keys failed key-check',
      })
    );
    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).toBeNull();
    expect(screen.getByText('locked')).toBeInTheDocument();
  });

  it('upgrades remembered-browser blobs to the checksummed format after a successful restore', async () => {
    const fakeKeys = createFakeKeys();

    localStorage.setItem('yidhan-vault-user-1-vault-remember-browser', 'true');
    localStorage.setItem(
      'yidhan-vault-user-1-vault-persisted-keys',
      JSON.stringify({ version: 1, encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).toBe(
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'deadbeef' })
    );
  });

  it('reports checksum failures during remembered-browser restore and clears persisted keys', async () => {
    localStorage.setItem('yidhan-vault-user-1-vault-remember-browser', 'true');
    localStorage.setItem(
      'yidhan-vault-user-1-vault-persisted-keys',
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'bad' })
    );
    mockImportSessionKeys.mockRejectedValue(new Error('Session blob integrity check failed'));

    render(
      <EncryptionProvider>
        <Probe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
        expect.objectContaining({
          category: 'vault',
          message: 'Persisted vault restore failed',
        }),
        expect.anything()
      );
    });

    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).toBeNull();
    expect(screen.getByText('locked')).toBeInTheDocument();
  });
});

describe('EncryptionContext vault state machine', () => {
  function seedRememberedKeys() {
    localStorage.setItem('yidhan-vault-user-1-vault-remember-browser', 'true');
    localStorage.setItem(
      'yidhan-vault-user-1-vault-persisted-keys',
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'deadbeef' })
    );
  }

  it('keeps remembered keys across auto-lock and restores only after activity', async () => {
    const fakeKeys = createFakeKeys();
    seedRememberedKeys();
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <ControlsProbe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    fireEvent.click(screen.getByRole('button', { name: 'Auto lock' }));

    await waitFor(() => {
      expect(screen.getByText('locked')).toBeInTheDocument();
    });

    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBeNull();
    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).not.toBeNull();

    fireEvent.mouseDown(document);

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    await waitFor(() => {
      expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).not.toBeNull();
    });
  });

  it('clears remembered keys on manual lock', async () => {
    const fakeKeys = createFakeKeys();
    seedRememberedKeys();
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <ControlsProbe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    fireEvent.click(screen.getByRole('button', { name: 'Manual lock' }));

    await waitFor(() => {
      expect(screen.getByText('locked')).toBeInTheDocument();
    });

    expect(sessionStorage.getItem('yidhan-vault-user-1-vault-session')).toBeNull();
    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).toBeNull();
  });

  it('clears remembered keys on sign-out even after the vault was auto-locked', async () => {
    const fakeKeys = createFakeKeys();
    seedRememberedKeys();
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    render(
      <EncryptionProvider>
        <ControlsProbe />
      </EncryptionProvider>
    );

    await waitFor(() => {
      expect(screen.getByText('unlocked')).toBeInTheDocument();
    });

    fireEvent.click(screen.getByRole('button', { name: 'Auto lock' }));

    await waitFor(() => {
      expect(screen.getByText('locked')).toBeInTheDocument();
    });
    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).not.toBeNull();

    fireEvent.click(screen.getByRole('button', { name: 'Sign out' }));

    expect(localStorage.getItem('yidhan-vault-user-1-vault-persisted-keys')).toBeNull();
  });
});

describe('EncryptionContext unlockWithPassphrase', () => {
  it('throws for incomplete vault metadata instead of treating it as an incorrect passphrase', async () => {
    signIn({
      encryption_salt: 'c2FsdA==',
      encryption_key_check: undefined,
      encryption_key_check_iv: undefined,
      encryption_key_check_version: 2,
    });

    render(
      <EncryptionProvider>
        <UnlockProbe />
      </EncryptionProvider>
    );

    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));

    await waitFor(() => {
      expect(
        screen.getByText('error:Vault metadata is incomplete. Please sign out and sign back in.')
      ).toBeInTheDocument();
    });

    expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
      expect.objectContaining({
        category: 'vault',
        message: 'Passphrase unlock missing key-check metadata',
      })
    );
    expect(mockVerifyKeyCheck).not.toHaveBeenCalled();
  });
});

describe('EncryptionContext wrapped-key migration (item 24)', () => {
  function MigrationProbe() {
    const { isUnlocked, unlockWithPassphrase, lockVault } = useEncryption();
    const [result, setResult] = useState('idle');
    return (
      <div>
        <div>{isUnlocked ? 'unlocked' : 'locked'}</div>
        <div>{result}</div>
        <button
          type="button"
          onClick={async () => {
            const success = await unlockWithPassphrase('correct-passphrase');
            setResult(success ? 'success' : 'incorrect');
          }}
        >
          Unlock
        </button>
        <button type="button" onClick={() => lockVault('manual')}>Manual lock</button>
      </div>
    );
  }

  function filledKeys(fill: number) {
    const keys = createFakeKeys();
    keys.rawEncryptionKey.fill(fill);
    keys.rawHashKey.fill(fill + 1);
    return keys;
  }

  function vaultWrites() {
    return server.write.mock.calls.filter(([sent]) => 'vault' in sent.data);
  }

  function renderProbe() {
    render(
      <EncryptionProvider>
        <MigrationProbe />
      </EncryptionProvider>
    );
  }

  it('unlocks a migrated account through the vault without deriving legacy keys or migrating again', async () => {
    signIn({ ...baseData, vault: validVault });
    mockUnlockVault.mockResolvedValue(filledKeys(3));

    renderProbe();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    await settle();

    expect(mockUnlockVault).toHaveBeenCalledWith('correct-passphrase', validVault, 'vault-user-1', undefined);
    expect(mockDeriveKeys).not.toHaveBeenCalled();
    expect(mockBuildMigratedVault).not.toHaveBeenCalled();
    expect(server.write).not.toHaveBeenCalled();
  });

  it('reports a wrong passphrase on a migrated account and does not migrate', async () => {
    signIn({ ...baseData, vault: validVault });
    mockUnlockVault.mockResolvedValue(null);
    mockDeriveKeys.mockResolvedValue(filledKeys(3));
    mockVerifyKeyCheck.mockResolvedValue(false);

    renderProbe();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByText('incorrect')).toBeInTheDocument());
    await settle();

    expect(screen.getByText('locked')).toBeInTheDocument();
    expect(mockBuildMigratedVault).not.toHaveBeenCalled();
    expect(server.write).not.toHaveBeenCalled();
  });

  it('falls back to the legacy path when the vault does not open, and never overwrites the vault', async () => {
    signIn({ ...baseData, vault: validVault });
    mockUnlockVault.mockResolvedValue(null);
    mockDeriveKeys.mockResolvedValue(filledKeys(3));
    mockVerifyKeyCheck.mockResolvedValue(true);

    renderProbe();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    await settle();

    expect(mockReportReliabilityIssue).toHaveBeenCalledWith(expect.objectContaining({
      message: 'Wrapped vault key did not open; unlocked through the legacy key path',
    }));
    expect(mockBuildMigratedVault).not.toHaveBeenCalled();
    expect(vaultWrites()).toHaveLength(0);
  });

  it('does not migrate over a vault version this client does not understand', async () => {
    signIn({ ...baseData, vault: { ...validVault, version: 2 } });
    mockDeriveKeys.mockResolvedValue(filledKeys(3));
    mockVerifyKeyCheck.mockResolvedValue(true);

    renderProbe();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    await settle();

    expect(mockUnlockVault).not.toHaveBeenCalled();
    expect(mockBuildMigratedVault).not.toHaveBeenCalled();
    expect(vaultWrites()).toHaveLength(0);
  });

  it('does not migrate after a failed legacy unlock', async () => {
    mockDeriveKeys.mockResolvedValue(filledKeys(3));
    mockVerifyKeyCheck.mockResolvedValue(false);

    renderProbe();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByText('incorrect')).toBeInTheDocument());
    await settle();

    expect(mockBuildMigratedVault).not.toHaveBeenCalled();
    expect(server.write).not.toHaveBeenCalled();
  });

  it('wraps a copy of K, so locking during the migration cannot make it wrap zeroed bytes', async () => {
    const keys = filledKeys(7);
    mockDeriveKeys.mockResolvedValue(keys);
    mockVerifyKeyCheck.mockResolvedValue(true);
    let release: () => void = () => {};
    let masterAtWrapTime: number[] = [];
    mockBuildMigratedVault.mockImplementation(async ({ master }: { master: Uint8Array }) => {
      await new Promise<void>((r) => { release = r; });
      masterAtWrapTime = Array.from(master);
      return validVault;
    });

    renderProbe();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    await waitFor(() => expect(mockBuildMigratedVault).toHaveBeenCalledTimes(1));

    fireEvent.click(screen.getByRole('button', { name: 'Manual lock' }));
    expect(screen.getByText('locked')).toBeInTheDocument();
    expect(keys.rawEncryptionKey.every((b) => b === 0)).toBe(true);

    await act(async () => { release(); await new Promise((r) => setTimeout(r, 0)); });
    expect(masterAtWrapTime.slice(0, 32).every((b) => b === 7)).toBe(true);
    expect(masterAtWrapTime.slice(32).every((b) => b === 8)).toBe(true);
  });

  /** Change what the server holds once the migration is wrapping the key. */
  function whileMigrating(change: () => void) {
    mockDeriveKeys.mockResolvedValue(filledKeys(3));
    mockVerifyKeyCheck.mockResolvedValue(true);
    mockBuildMigratedVault.mockImplementation(async () => {
      change();
      return validVault;
    });
  }

  async function unlockAndMigrate() {
    renderProbe();
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    await waitFor(() => expect(mockBuildMigratedVault).toHaveBeenCalled());
    await settle();
  }

  it('does not write the vault into a different account if the session changed during the migration', async () => {
    whileMigrating(() => { server.account.id = 'someone-else'; });
    await unlockAndMigrate();
    expect(vaultWrites()).toHaveLength(0);
    expect(mockReportReliabilityIssue).not.toHaveBeenCalled();
  });

  it('does not overwrite a vault another device wrote while this one was migrating', async () => {
    const theirs = { ...validVault, migratedAt: '2026-12-01T00:00:00.000Z' };
    whileMigrating(() => { server.data = { ...baseData, vault: theirs }; });
    await unlockAndMigrate();
    expect(vaultWrites()).toHaveLength(0);
    expect(server.data.vault).toEqual(theirs);
  });

  it('a write that lands between the read and the write is kept, and the migration still lands', async () => {
    whileMigrating(() => {
      server.write.mockImplementationOnce(async (sent) => {
        // Another tab upgrades the legacy key-check first.
        server.data = { ...baseData, encryption_key_check: 'upgraded' };
        return server.apply(sent);
      });
    });
    await unlockAndMigrate();
    await waitFor(() => expect(server.data.vault).toEqual(validVault));
    expect(server.data.encryption_key_check).toBe('upgraded');
    expect(vaultWrites()).toHaveLength(2);
  });

  it('a vault that lands between the read and the write is not overwritten', async () => {
    const theirs = { ...validVault, migratedAt: '2026-12-01T00:00:00.000Z' };
    whileMigrating(() => {
      server.write.mockImplementationOnce(async (sent) => {
        server.data = { ...baseData, vault: theirs };
        return server.apply(sent);
      });
    });
    await unlockAndMigrate();
    expect(vaultWrites()).toHaveLength(1);
    expect(server.data.vault).toEqual(theirs);
  });

  it('reports a migration as failed, not skipped, when the row cannot be read', async () => {
    whileMigrating(() => {
      server.read.mockImplementation(async () => ({ data: null, error: { message: 'offline', code: '' } }));
    });
    await unlockAndMigrate();
    await waitFor(() => expect(mockReportReliabilityIssue).toHaveBeenCalledWith(
      expect.objectContaining({ message: 'Vault migration to wrapped master key failed' }),
      expect.any(Error)
    ));
    expect(vaultWrites()).toHaveLength(0);
    expect(screen.getByText('unlocked')).toBeInTheDocument();
  });

  it('restores a migrated account against the vault key-check, not the legacy one', async () => {
    signIn({ ...baseData, vault: validVault });
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    const fakeKeys = createFakeKeys();
    mockImportSessionKeys.mockResolvedValue(fakeKeys);
    mockVerifyKeyCheck.mockResolvedValue(true);

    renderProbe();
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());

    expect(mockVerifyKeyCheck).toHaveBeenCalledTimes(1);
    expect(mockVerifyKeyCheck).toHaveBeenCalledWith(
      fakeKeys.encryptionKey,
      validVault.keyCheck,
      validVault.keyCheckIv,
      'vault-user-1',
      2
    );
    expect(server.write).not.toHaveBeenCalled();
  });
});

describe('EncryptionContext isRestoringKeys (shell-size plan C7)', () => {
  function StateProbe({ seen }: { seen: string[] }) {
    const { isUnlocked, isRestoringKeys, lockVault } = useEncryption();
    const state = isUnlocked ? 'unlocked' : isRestoringKeys ? 'restoring' : 'locked';
    if (seen[seen.length - 1] !== state) seen.push(state);
    return (
      <div>
        <div>{state}</div>
        <button type="button" onClick={() => lockVault('manual')}>Manual lock</button>
      </div>
    );
  }

  it('reports restoring from the first render until the restored keys arrive, never plain locked', async () => {
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(createFakeKeys());
    mockVerifyKeyCheck.mockResolvedValue(true);
    const seen: string[] = [];

    render(
      <EncryptionProvider>
        <StateProbe seen={seen} />
      </EncryptionProvider>
    );

    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    // The unlock screen would paint on a 'locked' frame; a reload must not have one.
    expect(seen).toEqual(['restoring', 'unlocked']);
  });

  it('settles to locked when there is nothing to restore', async () => {
    const seen: string[] = [];
    render(
      <EncryptionProvider>
        <StateProbe seen={seen} />
      </EncryptionProvider>
    );

    await waitFor(() => expect(screen.getByText('locked')).toBeInTheDocument());
    expect(seen).toEqual(['restoring', 'locked']);
  });

  it('settles to locked when the restore fails its key-check', async () => {
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(createFakeKeys());
    mockVerifyKeyCheck.mockResolvedValue(false);
    const seen: string[] = [];

    render(
      <EncryptionProvider>
        <StateProbe seen={seen} />
      </EncryptionProvider>
    );

    await waitFor(() => expect(screen.getByText('locked')).toBeInTheDocument());
    expect(seen).toEqual(['restoring', 'locked']);
  });

  it('does not report restoring after a manual lock', async () => {
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(createFakeKeys());
    mockVerifyKeyCheck.mockResolvedValue(true);
    const seen: string[] = [];

    render(
      <EncryptionProvider>
        <StateProbe seen={seen} />
      </EncryptionProvider>
    );
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());

    fireEvent.click(screen.getByRole('button', { name: 'Manual lock' }));
    await waitFor(() => expect(screen.getByText('locked')).toBeInTheDocument());
    expect(seen).toEqual(['restoring', 'unlocked', 'locked']);
  });

  // Gemini, PR 314: a restore cancelled by a user change used to settle as its own
  // user after the next user's restore had settled, leaving that user restoring for good.
  it("a cancelled restore for the previous user does not undo the next user's settled state", async () => {
    sessionStorage.setItem(
      'yidhan-vault-user-1-vault-session',
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    let finishFirstRestore: (keys: ReturnType<typeof createFakeKeys>) => void = () => {};
    mockImportSessionKeys.mockImplementationOnce(
      () => new Promise((resolve) => { finishFirstRestore = resolve; })
    );
    mockVerifyKeyCheck.mockResolvedValue(true);
    const seen: string[] = [];

    const view = render(
      <EncryptionProvider>
        <StateProbe seen={seen} />
      </EncryptionProvider>
    );
    // User A's restore is in flight.
    await waitFor(() => expect(mockImportSessionKeys).toHaveBeenCalledTimes(1));
    expect(screen.getByText('restoring')).toBeInTheDocument();

    // Switch to user B, who has nothing to restore. B's restore settles first.
    server.reset('vault-user-2', baseData);
    mockUseAuth.mockReturnValue({ user: server.user() });
    view.rerender(
      <EncryptionProvider>
        <StateProbe seen={seen} />
      </EncryptionProvider>
    );
    await waitFor(() => expect(screen.getByText('locked')).toBeInTheDocument());

    // Then A's cancelled restore finishes.
    await act(async () => { finishFirstRestore(createFakeKeys()); });
    await act(async () => { await Promise.resolve(); });

    expect(screen.getByText('locked')).toBeInTheDocument();
    expect(seen[seen.length - 1]).toBe('locked');
  });

  it('is never restoring for an account without encryption set up', async () => {
    server.reset('new-user');
    mockUseAuth.mockReturnValue({ user: server.user() });
    const seen: string[] = [];
    render(
      <EncryptionProvider>
        <StateProbe seen={seen} />
      </EncryptionProvider>
    );
    await waitFor(() => expect(server.getUser).toHaveBeenCalled());
    await act(async () => { await Promise.resolve(); });
    expect(seen).toEqual(['locked']);
  });
});

describe('EncryptionContext and the vault row (item 136)', () => {
  function RowProbe() {
    const { isUnlocked, vaultStatus, storedVault, retryVault, unlockWithPassphrase, lockVault } = useEncryption();
    const [error, setError] = useState('');
    return (
      <div>
        <div>{isUnlocked ? 'unlocked' : 'locked'}</div>
        <div data-testid="status">{vaultStatus}</div>
        <div data-testid="vault">{JSON.stringify(storedVault ?? null)}</div>
        <div data-testid="error">{error}</div>
        <button type="button" onClick={() => { void retryVault(); }}>Retry</button>
        <button type="button" onClick={() => { unlockWithPassphrase('p').catch((err: Error) => setError(err.message)); }}>Unlock</button>
        <button type="button" onClick={() => lockVault('manual')}>Manual lock</button>
        <button type="button" onClick={() => lockVault('auto-lock')}>Auto lock</button>
      </div>
    );
  }
  const readFails = async () => ({ data: null, error: { message: 'offline', code: '' } });
  const copyKey = `yidhan-${USER_ID}-vault-copy`;
  const tree = <EncryptionProvider><RowProbe /></EncryptionProvider>;

  async function openUnlocked() {
    sessionStorage.setItem(
      `yidhan-${USER_ID}-vault-session`,
      JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' })
    );
    mockImportSessionKeys.mockResolvedValue(createFakeKeys());
    mockVerifyKeyCheck.mockResolvedValue(true);
    render(tree);
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    await waitFor(() => expect(server.read).toHaveBeenCalledTimes(1));
  }

  it('an unlocked library stays unlocked when a later read fails, or finds no row', async () => {
    await openUnlocked();
    server.read.mockImplementation(readFails);
    await act(async () => { window.dispatchEvent(new Event('online')); });
    expect(screen.getByText('unlocked')).toBeInTheDocument();
    server.read.mockImplementation(async () => ({ data: null, error: null }));
    await act(async () => { window.dispatchEvent(new Event('online')); });
    expect(screen.getByText('unlocked')).toBeInTheDocument();
    expect(screen.getByTestId('status')).not.toHaveTextContent('not-set-up');
  });

  // Review finding: the row arrives while the restore runs, and used to cancel it for good.
  it.each([
    ['the fields the session held', () => {
      localStorage.clear();
      mockUseAuth.mockReturnValue({ user: { ...server.user(), user_metadata: { ...baseData, full_name: 'Writer' } } });
    }],
    ["this device's older copy", () => { server.data = { ...baseData, vault: validVault }; }],
  ])('a restore is not cancelled by a row that differs from %s', async (_name, arrange) => {
    arrange();
    sessionStorage.setItem(`yidhan-${USER_ID}-vault-session`, JSON.stringify({ encKey: 'enc', hashKey: 'hash', salt: 'salt' }));
    let finish!: () => void;
    mockImportSessionKeys.mockImplementation(() => new Promise((resolve) => { finish = () => resolve(createFakeKeys()); }));
    mockVerifyKeyCheck.mockResolvedValue(true);
    render(tree);
    await waitFor(() => expect(localStorage.getItem(copyKey)).toBe(JSON.stringify({ data: server.data, revision: server.revision })));
    await waitFor(() => expect(mockImportSessionKeys).toHaveBeenCalled());
    await act(async () => { finish(); });
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
  });

  it('coming back after an auto-lock restores the remembered keys although the row changed', async () => {
    localStorage.setItem(`yidhan-${USER_ID}-vault-remember-browser`, 'true');
    localStorage.setItem(
      `yidhan-${USER_ID}-vault-persisted-keys`,
      JSON.stringify({ version: 2, encKey: 'enc', hashKey: 'hash', salt: 'salt', checksum: 'deadbeef' })
    );
    mockVerifyKeyCheck.mockResolvedValue(true);
    mockImportSessionKeys.mockImplementation(async () => createFakeKeys());
    render(tree);
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
    fireEvent.click(screen.getByRole('button', { name: 'Auto lock' }));
    await waitFor(() => expect(screen.getByText('locked')).toBeInTheDocument());

    server.data = { ...baseData, vault: validVault };
    let finish!: () => void;
    mockImportSessionKeys.mockImplementation(() => new Promise((resolve) => { finish = () => resolve(createFakeKeys()); }));
    await act(async () => { document.dispatchEvent(new Event('visibilitychange')); });
    await waitFor(() => expect(screen.getByTestId('vault')).toHaveTextContent('wrappedKey'));
    await act(async () => { finish(); });
    await waitFor(() => expect(screen.getByText('unlocked')).toBeInTheDocument());
  });

  it("another device's change arrives when the app comes back to the foreground", async () => {
    await openUnlocked();
    server.data = { ...baseData, vault: validVault };
    await act(async () => { document.dispatchEvent(new Event('visibilitychange')); });
    await waitFor(() => expect(screen.getByTestId('vault')).toHaveTextContent('wrappedKey'));
    expect(screen.getByText('unlocked')).toBeInTheDocument();
  });

  it('going to the background reads nothing', async () => {
    await openUnlocked();
    const hidden = vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('hidden');
    await act(async () => { document.dispatchEvent(new Event('visibilitychange')); });
    hidden.mockRestore();
    expect(server.read).toHaveBeenCalledTimes(1);
  });

  it('a manual lock keeps the copy of the row, and signing out removes it', async () => {
    signIn(baseData);
    const app = render(tree);
    fireEvent.click(screen.getByRole('button', { name: 'Manual lock' }));
    expect(localStorage.getItem(copyKey)).not.toBeNull();
    mockUseAuth.mockReturnValue({ user: null });
    app.rerender(<EncryptionProvider><RowProbe /></EncryptionProvider>);
    await waitFor(() => expect(localStorage.getItem(copyKey)).toBeNull());
    window.dispatchEvent(new Event('online'));
    expect(localStorage.getItem(copyKey)).toBeNull();
  });

  it('with no row and no copy an unlock says the account could not be reached, and a retry recovers', async () => {
    localStorage.clear();
    server.read.mockImplementation(readFails);
    render(tree);
    await waitFor(() => expect(screen.getByTestId('status')).toHaveTextContent('unavailable'));
    fireEvent.click(screen.getByRole('button', { name: 'Unlock' }));
    await waitFor(() => expect(screen.getByTestId('error')).toHaveTextContent('Could not reach your account'));
    expect(mockDeriveKeys).not.toHaveBeenCalled();

    server.read.mockImplementation(async (userId) => server.select(userId));
    fireEvent.click(screen.getByRole('button', { name: 'Retry' }));
    await waitFor(() => expect(screen.getByTestId('status')).toHaveTextContent('set-up'));
  });
});
