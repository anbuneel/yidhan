/**
 * Accounts the iPhone app wrote, opened with the web code (169-1, 169-5).
 *
 * `tests/contract-fixtures/swift-store-vectors.json` holds five accounts as a
 * fake auth server held them after the iOS session and its Supabase metadata store
 * wrote to them (`StoreVectorTests.swift`): a migration, a key-check upgrade followed by
 * a migration, a recovery re-wrap under a new passphrase, a new account set up on
 * the phone from nothing, and one set up with the suggested words and no recovery key
 * (item 185). The web's own unlock services open each one here. Supabase is replaced by a stub; no unlock may write.
 *
 * Real Web Crypto and real Argon2id. Every secret in the file is fake.
 */

import { describe, it, expect, beforeAll, beforeEach, vi } from 'vitest';
import { webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

beforeAll(() => {
  if (!globalThis.crypto?.subtle) {
    Object.defineProperty(globalThis, 'crypto', {
      value: webcrypto,
      writable: true,
      configurable: true,
    });
  }
});

import { deriveKeys, fromBase64, verifyKeyCheck, KEY_CHECK_VERSION } from '../encryption';
import { isGeneratedPassphrase } from '../passphraseGenerator';
import { copyMasterKey } from '../vaultKey';
import { parseKeyCheckVersion, readRecoveryWrap, readVaultMetadata, selectKeyCheck } from '../vaultMetadata';
import { passphraseUnlock } from '../../services/vaultUnlock';
import { recoveryUnlock } from '../../services/recoveryKit';
import { createVaultStore } from '../../services/vaultStore';

// The services import the Supabase client. Every read fails, so the recovery unlock
// falls back to the metadata passed in, as it does offline.
const { server } = await vi.hoisted(async () => {
  const { createVaultServer } = await import('../../test/accountVaultServer');
  return { server: createVaultServer() };
});
vi.mock('../supabase', () => ({ supabase: server.client }));

beforeEach(() => {
  server.reset('user-1');
  server.read.mockResolvedValue({ data: null, error: { message: 'stub', code: '' } });
});

interface StoreAccount {
  name: string;
  from: string;
  userId: string;
  passphrase: string;
  oldPassphrase?: string;
  recoveryKeyText?: string;
  masterKeyHex: string;
  writes: number;
  metadata: Record<string, unknown>;
}

const file = JSON.parse(
  readFileSync(resolve(process.cwd(), 'tests/contract-fixtures/swift-store-vectors.json'), 'utf8')
) as { accounts: StoreAccount[] };

const hex = (bytes: Uint8Array) => Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('');

const unlock = (account: StoreAccount, passphrase: string) =>
  passphraseUnlock({
    passphrase,
    salt: fromBase64(account.metadata.encryption_salt as string),
    userId: account.userId,
    metadata: account.metadata,
    store: createVaultStore(),
  });

describe('swift-store-vectors.json, read by the web code', () => {
  it('has the five accounts iOS wrote', () => {
    expect(file.accounts.map((account) => account.name)).toEqual([
      'migrated-by-ios',
      'key-check-upgraded-and-migrated-by-ios',
      'rewrapped-by-ios',
      'set-up-by-ios',
      'set-up-by-ios-without-recovery-key',
    ]);
    expect(file.accounts.map((account) => account.writes)).toEqual([1, 2, 1, 1, 1]);
  });

  it('reads a complete vault and a current legacy key check in each', () => {
    for (const account of file.accounts) {
      expect(readVaultMetadata(account.metadata.vault).status, account.name).toBe('valid');
      expect(parseKeyCheckVersion(account.metadata.encryption_key_check_version), account.name).toBe(KEY_CHECK_VERSION);
      expect(selectKeyCheck(account.metadata).source, account.name).toBe('vault');
      // The field no build knows is still there.
      expect(account.metadata.some_future_field, account.name).toEqual({ kept: true });
    }
  });

  it('unlocks each account through the vault, to the same K, with nothing left to migrate', async () => {
    for (const account of file.accounts) {
      const result = await unlock(account, account.passphrase);
      if (!result) throw new Error(`${account.name} did not unlock`);
      expect(hex(copyMasterKey(result.keys)), account.name).toBe(account.masterKeyHex);
      expect(result.migration, account.name).toBeNull();
      const check = selectKeyCheck(account.metadata);
      expect(
        await verifyKeyCheck(result.keys.encryptionKey, check.keyCheck as string, check.keyCheckIv as string, account.userId, 2),
        account.name
      ).toBe(true);
    }
    // No key-check upgrade and no migration: the web has nothing to write.
    expect(server.write).not.toHaveBeenCalled();
  }, 60_000);

  it('opens the upgraded legacy key check in format v2 with the same K', async () => {
    const account = file.accounts.find((entry) => entry.name === 'key-check-upgraded-and-migrated-by-ios');
    if (!account) throw new Error('missing account');
    const result = await unlock(account, account.passphrase);
    if (!result) throw new Error('did not unlock');
    expect(
      await verifyKeyCheck(
        result.keys.encryptionKey,
        account.metadata.encryption_key_check as string,
        account.metadata.encryption_key_check_iv as string,
        account.userId,
        2
      )
    ).toBe(true);
  }, 60_000);

  it('after the re-wrap: the old passphrase fails, the recovery key still opens', async () => {
    const account = file.accounts.find((entry) => entry.name === 'rewrapped-by-ios');
    if (!account?.oldPassphrase || !account.recoveryKeyText) throw new Error('missing account');
    expect(await unlock(account, account.oldPassphrase)).toBeNull();
    const vault = account.metadata.vault as Record<string, unknown>;
    expect(readRecoveryWrap(vault.recoveryWrap).status).toBe('valid');
    expect(vault.wrapVersion).toBe(2);
    expect(vault.keyCheckVersion).toBe(2);

    const recovered = await recoveryUnlock({
      recoveryKey: account.recoveryKeyText,
      userId: account.userId,
      salt: fromBase64(account.metadata.encryption_salt as string),
      metadata: account.metadata,
      store: createVaultStore(),
    });
    expect(recovered.status).toBe('ok');
    if (recovered.status !== 'ok') return;
    expect(hex(copyMasterKey(recovered.keys))).toBe(account.masterKeyHex);
    recovered.reset.discard();
    expect(server.write).not.toHaveBeenCalled();
  }, 60_000);

  it('opens the account set up on the phone: passphrase and recovery key, as the web sets one up', async () => {
    const account = file.accounts.find((entry) => entry.name === 'set-up-by-ios');
    if (!account?.recoveryKeyText) throw new Error('missing account');
    // The fields the web's own setup writes (`accountSetup.ts`), and the one no build knows.
    expect(Object.keys(account.metadata).sort()).toEqual([
      'encryption_key_check',
      'encryption_key_check_iv',
      'encryption_key_check_version',
      'encryption_salt',
      'encryption_version',
      'some_future_field',
      'vault',
    ]);
    expect(account.metadata.encryption_version).toBe(1);
    const vault = account.metadata.vault as Record<string, unknown>;
    expect(vault.wrapVersion).toBe(1);
    expect(vault.keyCheckVersion).toBe(1);
    expect(readRecoveryWrap(vault.recoveryWrap).status).toBe('valid');

    // A wrong passphrase opens nothing.
    expect(await unlock(account, `${account.passphrase} `)).toBeNull();

    // The legacy key check is retired, as the web's setup writes it: neither the legacy
    // derivation of the right passphrase nor K opens it, so the passphrase opens only
    // through the vault.
    const legacyCheck = {
      keyCheck: account.metadata.encryption_key_check as string,
      keyCheckIv: account.metadata.encryption_key_check_iv as string,
      version: parseKeyCheckVersion(account.metadata.encryption_key_check_version) ?? KEY_CHECK_VERSION,
    };
    const legacyKeys = await deriveKeys(account.passphrase, fromBase64(account.metadata.encryption_salt as string));
    expect(
      await verifyKeyCheck(legacyKeys.encryptionKey, legacyCheck.keyCheck, legacyCheck.keyCheckIv, account.userId, legacyCheck.version)
    ).toBe(false);
    const opened = await unlock(account, account.passphrase);
    if (!opened) throw new Error('did not unlock');
    expect(
      await verifyKeyCheck(opened.keys.encryptionKey, legacyCheck.keyCheck, legacyCheck.keyCheckIv, account.userId, legacyCheck.version)
    ).toBe(false);

    const recovered = await recoveryUnlock({
      recoveryKey: account.recoveryKeyText,
      userId: account.userId,
      salt: fromBase64(account.metadata.encryption_salt as string),
      metadata: account.metadata,
      store: createVaultStore(),
    });
    expect(recovered.status).toBe('ok');
    if (recovered.status !== 'ok') return;
    expect(hex(copyMasterKey(recovered.keys))).toBe(account.masterKeyHex);
    recovered.reset.discard();
    expect(server.write).not.toHaveBeenCalled();
  }, 60_000);

  it('opens the account set up with the suggested words, and reads it as having no recovery key', async () => {
    const account = file.accounts.find((entry) => entry.name === 'set-up-by-ios-without-recovery-key');
    if (!account) throw new Error('missing account');
    expect(isGeneratedPassphrase(account.passphrase)).toBe(true);
    // Left out. Null or an empty object would read as damaged.
    expect(account.metadata.vault).not.toHaveProperty('recoveryWrap');
    const vault = readVaultMetadata(account.metadata.vault);
    if (vault.status !== 'valid') throw new Error('no valid vault');
    expect(readRecoveryWrap((account.metadata.vault as Record<string, unknown>).recoveryWrap).status).toBe('absent');
    expect(await unlock(account, `${account.passphrase}-more`)).toBeNull();
  }, 60_000);
});
